#!/usr/bin/env python3
"""Create your licensing key pair. Run this ONCE.

  python3 tools/keygen.py

It writes `origin_private_key.pem` (keep it secret and backed up; anyone who has it can
issue licenses) and prints the public key. Paste that into Origin/Core/Config.swift as
`publicKeyBase64`. Until you do, the app runs as an unlicensed development build.

Needs:  pip install cryptography
"""
import base64
import os
import sys

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

OUT = "origin_private_key.pem"

if os.path.exists(OUT):
    sys.exit(f"{OUT} already exists. Refusing to overwrite it.")

key = Ed25519PrivateKey.generate()
pem = key.private_bytes(
    serialization.Encoding.PEM,
    serialization.PrivateFormat.PKCS8,
    serialization.NoEncryption(),
)
with open(OUT, "wb") as f:
    f.write(pem)
os.chmod(OUT, 0o600)

public_raw = key.public_key().public_bytes(
    serialization.Encoding.Raw, serialization.PublicFormat.Raw
)
print(f"Wrote {OUT}  (keep this private!)\n")
print("Paste this into Origin/Core/Config.swift:\n")
print(f'    static let publicKeyBase64 = "{base64.b64encode(public_raw).decode()}"')
