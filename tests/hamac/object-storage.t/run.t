La capacité `object_storage` (S3) a un contrat déclaré dans le vocabulaire :
les gabarits des consommateurs lisent `{~.object_storage.<champ>}`.

  $ hamac resolve app.loaf providers --seed 42 2>&1 | sed -n '/Wiring/,$p'
  Wiring:
    app.s3 -> garage
      inject: S3_ACCESS_KEY=z72SYu7MDwnY8NCONRJs
      inject: S3_BUCKET=app-data
      inject: S3_ENDPOINT=http://garage-app-s3:3900
      inject: S3_REGION=eu-west-1
      inject: S3_SECRET_KEY=Mfb5QNVfDvXs1etrbNguG1sdz0MnC3n6uH1Pbi0Q

Un provider de `object_storage` doit remplir le bloc du contrat (E024) :

  $ cat > no-block.loaf <<'EOF'
  > loaf 0.1.
  > use hamac 0.2.
  > service broken { runtime http. capability object_storage. }
  > EOF
  $ hamac validate no-block.loaf
  no-block.loaf: service (name=broken, runtime=http)
  hamac: [ERROR] no-block.loaf:3:32: [E024] broken provides the capability object_storage without an object_storage block
  [1]

Un bloc de contrat n'est admis que pour un provider de la capacité (E024) :

  $ cat > no-provider.loaf <<'EOF'
  > loaf 0.1.
  > use hamac 0.2.
  > service plain { runtime http. }
  > object_storage plain { endpoint "http://x". bucket "b". access_key "a". secret_key "s". region "r". }
  > EOF
  $ hamac validate no-provider.loaf
  no-provider.loaf: service (name=plain, runtime=http)
  hamac: [ERROR] no-provider.loaf:4:1: [E024] object_storage block of plain, which is not a service providing object_storage
  [1]

Un attribut mal orthographié du contrat est refusé (L001) :

  $ sed 's/object_storage.endpoint/object_storage.endpoin/' app.loaf > typo.loaf
  $ hamac validate typo.loaf providers/garage.loaf
  hamac: [ERROR] typo.loaf:13:5: [L001] object_storage.endpoin: block object_storage has no attribute endpoin
  [1]
