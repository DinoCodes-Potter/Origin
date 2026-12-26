# Security policy

## Supported versions

Only the [latest release](../../releases/latest) gets security fixes.

## Reporting a vulnerability

Please **do not** open a public issue for a security problem.

Report it privately: go to the repository's **Security** tab and choose **Report a vulnerability**. If that button is not there, open an issue that only asks for a private way to get in touch, with no details.

Include:

- the Origin and macOS versions
- the steps to reproduce it
- what someone could do with it

Leave out your own files, paths and keys. This is a one-person project, so replies may take a few days. Please allow time for a fix before sharing the details publicly.

## What counts

- Files, file contents or the search index being sent off your Mac without your asking
- A way to open the Private Vault or read its files without authenticating
- Origin deleting, moving or overwriting files you did not ask it to
- A downloaded model or program being run without passing its checksum
- A file or website that makes Origin run commands or code

## Good to know

- Releases are not notarized by Apple. Each one includes `SHA256SUMS.txt`, so you can check your download with `shasum -a 256 -c SHA256SUMS.txt`.
- Origin is not sandboxed, because it needs to see your files.
- Optional models run in a local server that only listens on your own Mac (`127.0.0.1`). It does not ask for a password, so other software on the same Mac could reach it while it runs.
- The search index is stored on your Mac and is not encrypted by Origin. Turn on FileVault to protect it if your Mac is lost.
