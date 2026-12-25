#!/usr/bin/env python3
"""Issue a license key for a customer.

  python3 tools/make_license.py customer@example.com

Send the printed key to the customer. They paste it into Origin > Settings > License.
Uses origin_private_key.pem from tools/keygen.py (override with ORIGIN_KEY=path).
"""
import base64
import os
import sys

from cryptography.hazmat.primitives import serialization

KEY_PATH = os.environ.get("ORIGIN_KEY", "origin_private_key.pem")


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def make_license(email: str, private_key) -> str:
    payload = email.strip().encode("utf-8")
    return f"{b64url(payload)}.{b64url(private_key.sign(payload))}"


if __name__ == "__main__":
    if len(sys.argv) != 2 or "@" not in sys.argv[1]:
        sys.exit("usage: make_license.py customer@example.com")
    with open(KEY_PATH, "rb") as f:
        key = serialization.load_pem_private_key(f.read(), password=None)
    print(make_license(sys.argv[1], key))
