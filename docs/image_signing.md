# Image signing

All images are cryptographically signed to ensure their authenticity and
avoid tampering.

As this is one of those "set once and forget once something goes wrong" activity,
I'm adding some notes here around the signature process, the certificates
involved and how to renew/revoke them then the time comes or an urgent action
is required.

BTW, you don't need the whole signature setup to bake your own images.
So, unless you're trying to setup image signature for your own project (fork it!),
or if you're a malevolent agent trying to hack the signature setup,
you can safely skip this document.

## Update bundle signing

Rugix **requires** every update bundle to be cryptographically verified
before installation. Images therefore ship a trusted root certificate and
`/etc/rugix/ctrl.toml` (`recipes/update-signing/`), and bundles are signed
with a dedicated signer certificate at build time.

Key hierarchy (self-signed CA, EC prime256v1, per the rugix docs):

- **root.key / root.crt** — the update CA, valid 10 years. `root.crt` is
  public, lives in the repo (`recipes/update-signing/files/root.crt`) and is
  baked into every image at `/etc/rugix/root.crt`.
  **`root.key` is the root secret key**: it needs to be stored safely.
  Keep it offline (password manager? backup?). It's a good idea to avoid keeping
  it on a build server.
- **signer.key / signer.crt** — 1-year certificate signed by the CA, used to
  sign bundles. Store it in `secrets/update-signing/` for local builds. 
  Set it as GitHub Actions secrets `UPDATE_SIGNER_CRT` / `UPDATE_SIGNER_KEY`.

`build.sh` signs `system.rugixb` automatically when
`secrets/update-signing/signer.{key,crt}` exist.
If the key are missing, it prints a warning and leaves the bundle
unsigned.
CI signs via `scripts/sign-bundle.sh` as it uses the `./run-bake` command instead.

### Yearly signer renewal: reminder

The signer certificate expires after one year. Devices check the signer
certificate's validity against their clock at install time, so an expired
signer means **no updates install anymore**.

To renew the certificate, make sure you have a copy of the root key locally,
and issue the following command(s):

```bash
cd secrets/update-signing
openssl ecparam -name prime256v1 -genkey -noout -out signer.key.new
openssl req -new -key signer.key.new -out signer.csr -subj "/CN=pl4yrs Update Signer"
openssl x509 -req -in signer.csr \
    -CA root.crt -CAkey root.key -CAcreateserial \
    -out signer.crt.new -days 365 \
    -extfile <(printf "basicConstraints=CA:FALSE\nkeyUsage=digitalSignature")

# Rename for convenience
mv signer.key.new signer.key signer.crt.new signer.crt && rm signer.csr
# Important, remember to update UPDATE_SIGNER_CRT / UPDATE_SIGNER_KEY GitHub secrets.
```

Renewing the signer does **not** require any device or image change: devices only
trust the root CA.

If the root key is ever compromised or expires (10 years), devices can only
be migrated to a new root by shipping an image/bundle signed with the old
one.

If this project is still around in 9 years (who knows!?!), it's probably a good time
to rotate the key! I'm pretty sure by then I'll have forgotten how to do any of this,
so here comes the friendly reminder for my future self.

### Root certificate renewal/rotation: reminder

Remember that a new root certificate requires a new image to be distributed
with the new CA baked into it before it's used to sign new images.
i.e. we should do it well ahead of time.

1. Generate the new root CA:

```bash
mkdir -p secrets/update-signing # We probably won't have this around by then
cd secrets/update-signing
openssl ecparam -name prime256v1 -genkey -noout -out root.key.new
openssl req -new -x509 -key root.key.new -out root.crt.new -days 3650 \
    -subj "/CN=pl4yrs Update CA" \
    -addext "basicConstraints=critical,CA:TRUE"
```

2. Replace `recipes/update-signing/files/root.crt` in the repo with
   `root.crt.new` — new images and OTA payloads now carry the new root.
3. **Sign the migration bundle with the old signer** (it still chains to the
   old root, which is what the not-yet-migrated fleet trusts). Devices
   installing it accept it under the old root and boot into an image that
   trusts the new one. I'm pretty sure I'll mess this one up at least once.
4. Re-issue the signer certificate under the **new** root (same commands as
   the yearly renewal above, using `root.key.new`), update the GitHub
   secrets, and replace local copies of `signer.{key,crt}`.
5. Important: Bundles **can also be dual-signed** during the transition with
   `rugix-bundler signatures add`, so devices accept them whether they still
   trust the old root or already the new one.
5. Once the fleet has migrated (need to figure out a way for that), we can retire
   the old root key securely.

So, if you, myself from 9 years in the future, found this documentation helpful, you
should thank yourself from 9 years ago for putting in the effort.
