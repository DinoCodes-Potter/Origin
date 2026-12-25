# Licensing and selling

Licensing works offline: a 14-day trial, then a key. While `publicKeyBase64` is empty, the app runs as a development build with no trial or paywall.

1. `pip install cryptography`
2. `python3 tools/keygen.py` writes `origin_private_key.pem` and prints a public key. Back up the private key and **never commit it**.
3. Paste the public key into `Origin/Core/Config.swift`.
4. Set `purchaseURL` in the same file to your checkout page.
5. After each sale, run `python3 tools/make_license.py buyer@example.com` and send the printed key.
