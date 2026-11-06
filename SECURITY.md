# Security Policy

## Reporting a Vulnerability

Please **do not** report security vulnerabilities through public GitHub issues, discussions, or pull requests.

Report suspected vulnerabilities privately via [GitHub Private Vulnerability Reporting](https://github.com/ORNL/Camera-emulator/security/advisories/new) or contact the repository maintainer `@tyronechrisharris` directly.

## Deployment Scope & Hygiene

- This emulator is intended for isolated test networks only and does not enable RTSP/WebRTC authentication or TLS by default. Bind `CAMERA_BIND_IP` to a trusted test-LAN interface and never expose the published ports to the public internet.
- Never commit `.env` files, credentials, private keys, or internal host/IP inventory details.
