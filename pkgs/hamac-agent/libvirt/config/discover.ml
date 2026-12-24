(* SPDX-License-Identifier: AGPL-3.0-only *)
(* Copyright (C) 2026 OCamlPro <contact@ocamlpro.com> *)

(* Options de compilation et d'édition de liens de libvirt, écrites dans
   c_flags.sexp et c_library_flags.sexp pour la stanza de la bibliothèque.

   Par ordre de priorité : LIBVIRT_CFLAGS / LIBVIRT_LIBS, telles quelles ;
   pkg-config (libvirt.pc, installé par libvirt-dev, libvirt-devel ou
   Homebrew) ; le système (-lvirt). La configuration retenue est vérifiée en
   compilant et liant un programme qui appelle virGetVersion : une libvirt
   absente est signalée ici, avec la marche à suivre. *)

module C = Configurator.V1

let words s = String.split_on_char ' ' s |> List.filter (( <> ) "")

let env v =
  match Sys.getenv_opt v with
  | Some s when String.trim s <> "" -> Some s
  | _ -> None

let probe =
  {|
#include <stddef.h>
#include <libvirt/libvirt.h>
int main(void) {
  unsigned long v;
  return virGetVersion(&v, NULL, NULL) < 0;
}
|}

let () =
  C.main ~name:"libvirt" (fun c ->
      let works (_, cflags, libs) =
        C.c_test c probe ~c_flags:cflags ~link_flags:libs
      in
      let candidates =
        match (env "LIBVIRT_CFLAGS", env "LIBVIRT_LIBS") with
        | Some f, Some l ->
            [ ("LIBVIRT_CFLAGS/LIBVIRT_LIBS", words f, words l) ]
        | _ ->
            (match C.Pkg_config.get c with
              | None -> []
              | Some pc -> (
                  match C.Pkg_config.query pc ~package:"libvirt" with
                  | Some p -> [ ("pkg-config", p.cflags, p.libs) ]
                  | None -> []))
            @ [ ("system", [], [ "-lvirt" ]) ]
      in
      match List.find_opt works candidates with
      | Some (_, cflags, libs) ->
          C.Flags.write_sexp "c_flags.sexp" cflags;
          C.Flags.write_sexp "c_library_flags.sexp" libs
      | None ->
          C.die
            "libvirt not found. Install its development files: libvirt-dev \
             (Debian, Ubuntu), libvirt-devel (Fedora), libvirt (Homebrew); or \
             give LIBVIRT_CFLAGS and LIBVIRT_LIBS. Tried: %s"
            (String.concat ", " (List.map (fun (n, _, _) -> n) candidates)))
