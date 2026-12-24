/* SPDX-License-Identifier: AGPL-3.0-only */
/* Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> */

/* Minimal OCaml binding of libvirt: what the agent's driver needs, no more.

   A connection is a custom block holding a virConnectPtr, closed by its
   finaliser or by hamac_virt_close. Domains and volumes are never exposed:
   each call looks them up by name and frees them before returning, so that
   no handle outlives its connection.

   The runtime lock is released around every libvirt call: the arguments
   are copied to C before, and libvirt never calls back into OCaml (its
   default error handler, which prints to stderr, is replaced by a silent
   one). libvirt connections may be used from several threads at once.

   A libvirt error becomes the OCaml exception registered as
   "hamac.libvirt.error", carrying libvirt's error code
   (virErrorNumber) and message. */

#include <stdlib.h>
#include <string.h>

#include <libvirt/libvirt.h>
#include <libvirt/virterror.h>

#define CAML_NAME_SPACE
#include <caml/mlvalues.h>
#include <caml/memory.h>
#include <caml/alloc.h>
#include <caml/custom.h>
#include <caml/fail.h>
#include <caml/callback.h>
#include <caml/threads.h>

/* ------------------------------------------------------------------ */
/* Errors                                                             */
/* ------------------------------------------------------------------ */

static void silent(void *data, virErrorPtr e) { (void)data; (void)e; }

struct err {
  int code;
  char *message;
};

/* Taken right after the failing call, while the runtime lock is released:
   libvirt keeps the last error per thread. */
static struct err last_error(const char *what) {
  struct err e;
  virErrorPtr v = virGetLastError();
  e.code = v ? v->code : VIR_ERR_INTERNAL_ERROR;
  e.message = strdup(v && v->message ? v->message : what);
  return e;
}

static void raise_err(struct err e) {
  CAMLparam0();
  CAMLlocal2(msg, arg);
  const value *exn = caml_named_value("hamac.libvirt.error");
  msg = caml_copy_string(e.message ? e.message : "libvirt error");
  free(e.message);
  if (exn == NULL) caml_failwith(String_val(msg));
  arg = caml_alloc_tuple(2);
  Store_field(arg, 0, Val_int(e.code));
  Store_field(arg, 1, msg);
  caml_raise_with_arg(*exn, arg);
  CAMLnoreturn;
}

/* ------------------------------------------------------------------ */
/* Connections                                                        */
/* ------------------------------------------------------------------ */

#define Conn_val(v) (*((virConnectPtr *)Data_custom_val(v)))

static void conn_finalize(value v) {
  virConnectPtr c = Conn_val(v);
  if (c != NULL) {
    virConnectClose(c);
    Conn_val(v) = NULL;
  }
}

static struct custom_operations conn_ops = {
    "hamac.libvirt.connection", conn_finalize,
    custom_compare_default,     custom_hash_default,
    custom_serialize_default,   custom_deserialize_default,
    custom_compare_ext_default, custom_fixed_length_default};

static virConnectPtr conn_of(value v) {
  virConnectPtr c = Conn_val(v);
  if (c == NULL) {
    struct err e = {VIR_ERR_INVALID_CONN, strdup("connection closed")};
    raise_err(e);
  }
  return c;
}

/* Copies of OCaml strings, made before the runtime lock is released. */
static char *dup(value s) { return strdup(String_val(s)); }

CAMLprim value hamac_virt_open(value uri) {
  CAMLparam1(uri);
  CAMLlocal1(res);
  char *u = dup(uri);
  virConnectPtr c;
  struct err e = {0, NULL};
  virSetErrorFunc(NULL, silent);
  caml_release_runtime_system();
  c = virConnectOpen(u);
  if (c == NULL) e = last_error("cannot connect");
  caml_acquire_runtime_system();
  free(u);
  if (c == NULL) raise_err(e);
  res = caml_alloc_custom(&conn_ops, sizeof(virConnectPtr), 0, 1);
  Conn_val(res) = c;
  CAMLreturn(res);
}

CAMLprim value hamac_virt_close(value conn) {
  CAMLparam1(conn);
  conn_finalize(conn);
  CAMLreturn(Val_unit);
}

/* ------------------------------------------------------------------ */
/* Domains                                                            */
/* ------------------------------------------------------------------ */

/* (name, state, reason) list, in libvirt's order. */
CAMLprim value hamac_virt_domains(value conn) {
  CAMLparam1(conn);
  CAMLlocal3(list, cell, item);
  virConnectPtr c = conn_of(conn);
  virDomainPtr *doms = NULL;
  int n, i;
  int *states = NULL, *reasons = NULL;
  char **names = NULL;
  struct err e = {0, NULL};
  caml_release_runtime_system();
  n = virConnectListAllDomains(c, &doms, 0);
  if (n < 0)
    e = last_error("cannot list domains");
  else {
    states = calloc(n + 1, sizeof(int));
    reasons = calloc(n + 1, sizeof(int));
    names = calloc(n + 1, sizeof(char *));
    for (i = 0; i < n; i++) {
      const char *name = virDomainGetName(doms[i]);
      names[i] = strdup(name ? name : "");
      if (virDomainGetState(doms[i], &states[i], &reasons[i], 0) < 0) {
        states[i] = VIR_DOMAIN_NOSTATE;
        reasons[i] = 0;
      }
      virDomainFree(doms[i]);
    }
    free(doms);
  }
  caml_acquire_runtime_system();
  if (n < 0) raise_err(e);
  list = Val_emptylist;
  for (i = n - 1; i >= 0; i--) {
    item = caml_alloc_tuple(3);
    Store_field(item, 0, caml_copy_string(names[i]));
    Store_field(item, 1, Val_int(states[i]));
    Store_field(item, 2, Val_int(reasons[i]));
    free(names[i]);
    cell = caml_alloc(2, 0);
    Store_field(cell, 0, item);
    Store_field(cell, 1, list);
    list = cell;
  }
  free(names);
  free(states);
  free(reasons);
  CAMLreturn(list);
}

enum domain_op { OP_XML, OP_CREATE, OP_SHUTDOWN, OP_DESTROY, OP_UNDEFINE, OP_STATE };

/* Looks the domain up by name and applies [op]. For OP_XML the result is
   the XML text, for OP_STATE "state reason" packed in [*state]. */
static value domain_op(value conn, value name, enum domain_op op,
                       unsigned int flags) {
  CAMLparam2(conn, name);
  CAMLlocal2(res, pair);
  virConnectPtr c = conn_of(conn);
  char *n = dup(name);
  char *xml = NULL;
  int ok = 0, state = 0, reason = 0;
  struct err e = {0, NULL};
  virDomainPtr d;
  caml_release_runtime_system();
  d = virDomainLookupByName(c, n);
  if (d == NULL)
    e = last_error("no such domain");
  else {
    switch (op) {
    case OP_XML:
      xml = virDomainGetXMLDesc(d, flags);
      ok = xml != NULL;
      break;
    case OP_CREATE:
      ok = virDomainCreate(d) == 0;
      break;
    case OP_SHUTDOWN:
      ok = virDomainShutdown(d) == 0;
      break;
    case OP_DESTROY:
      ok = virDomainDestroy(d) == 0;
      break;
    case OP_UNDEFINE:
      ok = virDomainUndefineFlags(d, flags) == 0;
      break;
    case OP_STATE:
      ok = virDomainGetState(d, &state, &reason, 0) == 0;
      break;
    }
    if (!ok) e = last_error("libvirt call failed");
    virDomainFree(d);
  }
  caml_acquire_runtime_system();
  free(n);
  if (!ok) raise_err(e);
  switch (op) {
  case OP_XML:
    res = caml_copy_string(xml);
    free(xml);
    break;
  case OP_STATE:
    pair = caml_alloc_tuple(2);
    Store_field(pair, 0, Val_int(state));
    Store_field(pair, 1, Val_int(reason));
    res = pair;
    break;
  default:
    res = Val_unit;
  }
  CAMLreturn(res);
}

CAMLprim value hamac_virt_domain_xml(value c, value n) {
  return domain_op(c, n, OP_XML, 0);
}
CAMLprim value hamac_virt_domain_state(value c, value n) {
  return domain_op(c, n, OP_STATE, 0);
}
CAMLprim value hamac_virt_domain_create(value c, value n) {
  return domain_op(c, n, OP_CREATE, 0);
}
CAMLprim value hamac_virt_domain_shutdown(value c, value n) {
  return domain_op(c, n, OP_SHUTDOWN, 0);
}
CAMLprim value hamac_virt_domain_destroy(value c, value n) {
  return domain_op(c, n, OP_DESTROY, 0);
}

/* [full]: also the NVRAM and checkpoint metadata, which some drivers do
   not know and refuse as flags. */
CAMLprim value hamac_virt_domain_undefine(value c, value n, value full) {
  unsigned int flags = VIR_DOMAIN_UNDEFINE_MANAGED_SAVE |
                       VIR_DOMAIN_UNDEFINE_SNAPSHOTS_METADATA;
  if (Bool_val(full))
    flags |= VIR_DOMAIN_UNDEFINE_NVRAM | VIR_DOMAIN_UNDEFINE_CHECKPOINTS_METADATA;
  return domain_op(c, n, OP_UNDEFINE, flags);
}

CAMLprim value hamac_virt_domain_define(value conn, value xml) {
  CAMLparam2(conn, xml);
  virConnectPtr c = conn_of(conn);
  char *x = dup(xml);
  virDomainPtr d;
  struct err e = {0, NULL};
  caml_release_runtime_system();
  d = virDomainDefineXML(c, x);
  if (d == NULL)
    e = last_error("cannot define the domain");
  else
    virDomainFree(d);
  caml_acquire_runtime_system();
  free(x);
  if (d == NULL) raise_err(e);
  CAMLreturn(Val_unit);
}

/* ------------------------------------------------------------------ */
/* Storage volumes                                                    */
/* ------------------------------------------------------------------ */

enum vol_op { VOL_XML, VOL_PATH, VOL_DELETE, VOL_RESIZE };

static value volume_op(value conn, value pool, value name, enum vol_op op,
                       unsigned long long capacity) {
  CAMLparam3(conn, pool, name);
  CAMLlocal1(res);
  virConnectPtr c = conn_of(conn);
  char *p = dup(pool), *n = dup(name), *text = NULL;
  int ok = 0;
  struct err e = {0, NULL};
  virStoragePoolPtr sp;
  virStorageVolPtr v = NULL;
  caml_release_runtime_system();
  sp = virStoragePoolLookupByName(c, p);
  if (sp == NULL)
    e = last_error("no such storage pool");
  else {
    v = virStorageVolLookupByName(sp, n);
    if (v == NULL)
      e = last_error("no such storage volume");
    else {
      switch (op) {
      case VOL_XML:
        text = virStorageVolGetXMLDesc(v, 0);
        ok = text != NULL;
        break;
      case VOL_PATH:
        text = virStorageVolGetPath(v);
        ok = text != NULL;
        break;
      case VOL_DELETE:
        ok = virStorageVolDelete(v, 0) == 0;
        break;
      case VOL_RESIZE:
        ok = virStorageVolResize(v, capacity, 0) == 0;
        break;
      }
      if (!ok) e = last_error("libvirt call failed");
      virStorageVolFree(v);
    }
    virStoragePoolFree(sp);
  }
  caml_acquire_runtime_system();
  free(p);
  free(n);
  if (!ok) raise_err(e);
  if (op == VOL_XML || op == VOL_PATH) {
    res = caml_copy_string(text);
    free(text);
  } else
    res = Val_unit;
  CAMLreturn(res);
}

CAMLprim value hamac_virt_volume_xml(value c, value p, value n) {
  return volume_op(c, p, n, VOL_XML, 0);
}
CAMLprim value hamac_virt_volume_path(value c, value p, value n) {
  return volume_op(c, p, n, VOL_PATH, 0);
}
CAMLprim value hamac_virt_volume_delete(value c, value p, value n) {
  return volume_op(c, p, n, VOL_DELETE, 0);
}
CAMLprim value hamac_virt_volume_resize(value c, value p, value n, value bytes) {
  return volume_op(c, p, n, VOL_RESIZE, (unsigned long long)Int64_val(bytes));
}

CAMLprim value hamac_virt_volume_create(value conn, value pool, value xml) {
  CAMLparam3(conn, pool, xml);
  virConnectPtr c = conn_of(conn);
  char *p = dup(pool), *x = dup(xml);
  int ok = 0;
  struct err e = {0, NULL};
  virStoragePoolPtr sp;
  caml_release_runtime_system();
  sp = virStoragePoolLookupByName(c, p);
  if (sp == NULL)
    e = last_error("no such storage pool");
  else {
    virStorageVolPtr v = virStorageVolCreateXML(sp, x, 0);
    ok = v != NULL;
    if (ok)
      virStorageVolFree(v);
    else
      e = last_error("cannot create the volume");
    virStoragePoolFree(sp);
  }
  caml_acquire_runtime_system();
  free(p);
  free(x);
  if (!ok) raise_err(e);
  CAMLreturn(Val_unit);
}

/* Names of the volumes of a pool. */
CAMLprim value hamac_virt_volumes(value conn, value pool) {
  CAMLparam2(conn, pool);
  CAMLlocal2(list, cell);
  virConnectPtr c = conn_of(conn);
  char *p = dup(pool);
  char **names = NULL;
  int n = -1, i;
  struct err e = {0, NULL};
  virStoragePoolPtr sp;
  caml_release_runtime_system();
  sp = virStoragePoolLookupByName(c, p);
  if (sp == NULL)
    e = last_error("no such storage pool");
  else {
    virStorageVolPtr *vols = NULL;
    n = virStoragePoolListAllVolumes(sp, &vols, 0);
    if (n < 0)
      e = last_error("cannot list volumes");
    else {
      names = calloc(n + 1, sizeof(char *));
      for (i = 0; i < n; i++) {
        const char *name = virStorageVolGetName(vols[i]);
        names[i] = strdup(name ? name : "");
        virStorageVolFree(vols[i]);
      }
      free(vols);
    }
    virStoragePoolFree(sp);
  }
  caml_acquire_runtime_system();
  free(p);
  if (n < 0) raise_err(e);
  list = Val_emptylist;
  for (i = n - 1; i >= 0; i--) {
    cell = caml_alloc(2, 0);
    Store_field(cell, 0, caml_copy_string(names[i]));
    Store_field(cell, 1, list);
    list = cell;
    free(names[i]);
  }
  free(names);
  CAMLreturn(list);
}
