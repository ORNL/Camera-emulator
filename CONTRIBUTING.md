# Contributing to Camera Emulator

## Pull Request Workflow

1. Fork `ORNL/Camera-emulator` and create a feature branch from `main`.
2. Keep the runtime design strictly packet-copy (`-c copy`) with two publishers and on-demand MediaMTX proxies (`cam_01` through `cam_50`).
3. Run the static and media contract verifier before opening a pull request:

```bash
bash .fleet/verify.sh
```

4. Never commit `.env` files, credentials, SSH keys, generated `assets/prepared/` media, or internal lab IP addresses (use RFC 5737 `192.0.2.x` documentation addresses in examples).
