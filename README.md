# Camera Stream Emulator for Raspberry Pi 5

> [!IMPORTANT]
> **Active Development Notice:** This test emulator supports [ORNL/oscar](https://github.com/ORNL/oscar), an open-source research and development project from Oak Ridge National Laboratory (ORNL) that is **still under active development**. It is intended strictly for non-operational simulation and testing; please report OSCAR-related issues via [ORNL/oscar Issues](https://github.com/ORNL/oscar/issues).

This deployment presents **50 dual-stream camera endpoints**, main streams `cam_01` through `cam_50` and companion low-bitrate substreams `cam_01_low` through `cam_50_low`, from a single Raspberry Pi 5. That mirrors real dual-stream field IP cameras (such as Axis, Bosch, and Hikvision main stream plus compact mobile/low-bandwidth substream). The two tracked source recordings in `assets/` are normalized once into two profiles—main (H.264 640x480 @ 15 fps + AAC audio, closed 1.0 s GOP) and low-bitrate substream (H.264 Baseline 480x360 @ 10 fps, video-only, ~300 kbps, closed 1.0 s GOP). At runtime, the publishers copy prepared packets instead of decoding and re-encoding them.

The design uses five containers:

- `publisher-rpm-1` continuously loops `assets/prepared/RPM_1.mp4` into the internal MediaMTX path `source_01`.
- `publisher-rpm-2` continuously loops `assets/prepared/RPM_2.mp4` into the internal MediaMTX path `source_02`.
- `publisher-rpm-1-low` continuously loops `assets/prepared/RPM_1_low.mp4` into the internal MediaMTX path `source_01_low`.
- `publisher-rpm-2-low` continuously loops `assets/prepared/RPM_2_low.mp4` into the internal MediaMTX path `source_02_low`.
- `mediamtx` exposes `cam_01` through `cam_50` and `cam_01_low` through `cam_50_low`. Odd-numbered cameras proxy `source_01` / `source_01_low`; even-numbered cameras proxy `source_02` / `source_02_low`.

All four FFmpeg publishers use stream copy (`-c copy`). MediaMTX creates the public proxies on demand and remuxes the same compressed streams for its output protocols. There are no per-camera FFmpeg containers, H.264 encoders, scaling or frame-rate filters. The old generated timestamp overlay is intentionally absent because adding it would require video transcoding.

## Requirements

- Raspberry Pi 5 running a 64-bit OS
- Docker Engine with the Docker Compose v2 plugin (`docker compose`)
- A stable LAN address; this deployment uses `192.0.2.55`
- Wired Gigabit Ethernet is recommended for 50 simultaneous viewers
- Python 3.9 or newer for the validation scripts
- `ffmpeg` and `ffprobe` for one-time preparation and the verification tests

On Raspberry Pi OS, the test tools are available from the `ffmpeg` package:

```sh
sudo apt-get update
sudo apt-get install -y ffmpeg
```

## Deploy

Connect to the Pi and clone the project if it is not already present:

```sh
ssh <user>@192.0.2.55
git clone https://github.com/ORNL/Camera-emulator.git
cd Camera-emulator
```

Copy the target-Pi settings to `.env` to control host binding and WebRTC address advertisement:

```sh
cp .env.example .env
```

For this deployment, `.env` contains:

```dotenv
CAMERA_BIND_IP=192.0.2.55
CAMERA_ADVERTISE_IP=192.0.2.55
```

`CAMERA_BIND_IP` defaults to `0.0.0.0` when it is omitted, which listens on every Pi interface. The supplied `.env.example` instead restricts the published ports to the Pi's `192.0.2.55` LAN interface. With that stricter binding, pass `RTSP_HOST=192.0.2.55` to the test scripts because the ports are not bound to `127.0.0.1`.

`CAMERA_ADVERTISE_IP` defaults to `192.0.2.55`. It must be an address that WebRTC clients can reach; MediaMTX includes it in its ICE candidates. Update it and recreate the containers if the Pi's LAN address changes. This setting does not change the RTSP, RTMP, HLS or SRT URLs.

## Prepare the short-GOP assets

Before the first start, normalize both tracked source recordings:

```sh
./scripts/prepare-assets.sh
```

This is the only transcoding step. It creates four ignored derivatives under `assets/prepared/` using `libx264` with fixed, closed one-second GOPs (open GOP disabled):

- **Main streams** (`RPM_1.mp4`, `RPM_2.mp4`): 640x480 at 15 fps (`-g 15 -keyint_min 15 -sc_threshold 0`), H.264 High 3.1 (`-crf 23`), plus 128 kbps AAC audio (~880–970 kbps total).
- **Low-bitrate substreams** (`RPM_1_low.mp4`, `RPM_2_low.mp4`): 480x360 at 10 fps (`-g 10 -keyint_min 10 -sc_threshold 0`), H.264 Baseline 3.0 (`-crf 28 -maxrate 360k -bufsize 720k`), video-only (`-an`, ~295–315 kbps total).

The script writes each file atomically and validates frame rate, dimensions, codecs, audio presence/absence, bitrate cap (<= 450 kbps for substreams), the first random-access frame, all internal keyframe gaps and the loop seam. It skips a prepared file when that file is newer than its source, matches the current preparation recipe and still passes validation.

Rebuild all four derivatives after changing the preparation settings with:

```sh
FORCE_PREPARE_ASSETS=1 ./scripts/prepare-assets.sh
```

If publishers are already running, recreate all four publisher containers after preparation. The script replaces each derivative atomically, so an existing FFmpeg process can continue reading its previously opened file until it is restarted:

```sh
docker compose up -d --no-deps --force-recreate publisher-rpm-1 publisher-rpm-2 publisher-rpm-1-low publisher-rpm-2-low
```

The generated MP4s are deliberately not committed. Keep the tracked `assets/RPM_1.mp4` and `assets/RPM_2.mp4` source files, and run the preparation script on every fresh checkout or copy the already validated `assets/prepared/` directory to the deployment host. On a Pi, the one-time libx264 job can use substantial CPU for several minutes and temporarily requires disk space for the source files, completed derivatives and one in-progress temporary file. It does not add any encoder load after deployment starts.

Validate the prepared media and resolved configuration, pull the pinned images and start the emulator:

```sh
./scripts/validate-assets.sh
docker compose config --quiet
docker compose pull
docker compose up -d
docker compose ps
```

## Camera URLs

Replace `cam_01` in any URL below with a zero-padded camera number through `cam_50`, or append `_low` (`cam_01_low` through `cam_50_low`) for the companion low-bitrate video-only substream. `cam_00`, `cam_51` and unpadded names such as `cam_1` are not defined.

| Protocol | Main stream URL (`640x480 @ 15 fps`) | Low-bitrate substream URL (`480x360 @ 10 fps`, video-only) | Published port |
| --- | --- | --- | --- |
| RTSP over TCP | `rtsp://192.0.2.55:8554/cam_01` | `rtsp://192.0.2.55:8554/cam_01_low` | `8554/tcp` |
| RTMP | `rtmp://192.0.2.55:1935/cam_01` | `rtmp://192.0.2.55:1935/cam_01_low` | `1935/tcp` |
| HLS | `http://192.0.2.55:8888/cam_01/index.m3u8` | `http://192.0.2.55:8888/cam_01_low/index.m3u8` | `8888/tcp` |
| WebRTC player | `http://192.0.2.55:8889/cam_01` | `http://192.0.2.55:8889/cam_01_low` | `8889/tcp` plus `8189/udp` for ICE/media |
| WebRTC WHEP | `http://192.0.2.55:8889/cam_01/whep` | `http://192.0.2.55:8889/cam_01_low/whep` | `8889/tcp` plus `8189/udp` for ICE/media |
| SRT | `srt://192.0.2.55:8890?streamid=read:cam_01` | `srt://192.0.2.55:8890?streamid=read:cam_01_low` | `8890/udp` |

The table uses RTSP over TCP, which is also what both test scripts use. MediaMTX permits RTSP media over UDP as well; that mode uses `8554/tcp` for RTSP control plus `8000/udp` and `8001/udp` for RTP and RTCP.

For example, the last camera is `rtsp://192.0.2.55:8554/cam_50` with low-bitrate substream `rtsp://192.0.2.55:8554/cam_50_low`. Camera-to-asset assignment is stable across both stream tiers:

- `cam_01`, `cam_03`, ..., `cam_49` use `RPM_1.mp4` through `source_01`; `cam_01_low`, `cam_03_low`, ..., `cam_49_low` use `RPM_1_low.mp4` through `source_01_low`.
- `cam_02`, `cam_04`, ..., `cam_50` use `RPM_2.mp4` through `source_02`; `cam_02_low`, `cam_04_low`, ..., `cam_50_low` use `RPM_2_low.mp4` through `source_02_low`.

The internal `source_01`, `source_02`, `source_01_low`, and `source_02_low` paths are implementation details; clients should use the `cam_NN` and `cam_NN_low` paths.

## Operate the deployment

Run these commands from the project directory on the Pi.

```sh
# Current state
docker compose ps

# Follow all logs
docker compose logs -f --tail=100

# Follow only the server and four publishers
docker compose logs -f --tail=100 mediamtx publisher-rpm-1 publisher-rpm-2 publisher-rpm-1-low publisher-rpm-2-low

# Pause the deployment without deleting its containers
docker compose stop

# Resume stopped containers
docker compose start

# Stop and remove the deployment
docker compose down
```

After configuration, image or `.env` changes, apply the new settings with:

```sh
docker compose up -d --force-recreate
```

All five services use `restart: unless-stopped`. If Docker starts at boot, an unexpected process failure or Pi reboot brings the deployment back automatically:

```sh
sudo systemctl enable --now docker
```

A deployment that was deliberately stopped with `docker compose stop`, or removed with `docker compose down`, should not be treated as reboot-persistent. Run `docker compose start` or `docker compose up -d` respectively. After a reboot, allow up to 60 seconds for Docker, MediaMTX and all publishers to settle, then run the smoke test.

## Verify all 50 cameras

Run the scripts from the project root. With the supplied `.env` binding, this command checks every endpoint over RTSP/TCP from the Pi or another LAN machine:

```sh
RTSP_HOST=192.0.2.55 ./scripts/smoke-test.sh
```

It verifies that `cam_01` through `cam_50` each report H.264 video at 640x480 and 15 fps plus AAC audio. By default (`SMOKE_CHECK_SUBSTREAMS=auto`), it also checks `cam_01_low` and `cam_02_low` when exposed by the server, verifying H.264 video-only streams at 480x360 and 10 fps (and skipping cleanly on older servers that do not expose substreams). Set `SMOKE_CHECK_SUBSTREAMS=1` to require `cam_01_low` and `cam_02_low`, `SMOKE_CHECK_SUBSTREAMS=all` to verify all 50 substreams `cam_01_low` through `cam_50_low`, or `SMOKE_CHECK_SUBSTREAMS=0` to skip substream probes. For every checked path, the test decodes a live sample and requires independently decodable keyframes to be no more than 1.2 seconds apart. A successful line reports both the measured frame rate and maximum observed keyframe gap.

If `CAMERA_BIND_IP` is omitted or set to `0.0.0.0`, an on-Pi test can instead use the scripts' default `127.0.0.1` host:

```sh
./scripts/smoke-test.sh
```

Smoke-test settings can be overridden when diagnosing a slow or remote host:

```sh
RTSP_HOST=192.0.2.55 \
RTSP_PORT=8554 \
SMOKE_TIMEOUT_SECONDS=30 \
SMOKE_PARALLELISM=10 \
SMOKE_SAMPLE_SECONDS=5 \
SMOKE_MAX_KEYFRAME_GAP_SECONDS=1.2 \
SMOKE_CHECK_SUBSTREAMS=auto \
./scripts/smoke-test.sh
```

## Run the 75-second load test

The load test opens one RTSP/TCP stream-copy reader for each of the 50 cameras. Its default duration is 75 seconds, long enough to cross the loop boundary of both prepared files:

```sh
RTSP_HOST=192.0.2.55 ./scripts/load-test.sh
```

Run that command from a separate LAN machine when the test should include real network egress. The explicit `75` below is equivalent to the default duration:

```sh
RTSP_HOST=192.0.2.55 ./scripts/load-test.sh 75
```

The optional positional argument is the duration in seconds. It overrides `LOAD_TEST_DURATION_SECONDS`. Other available settings are:

```sh
RTSP_HOST=192.0.2.55 \
RTSP_PORT=8554 \
LOAD_TEST_DURATION_SECONDS=75 \
LOAD_TEST_IO_TIMEOUT_SECONDS=10 \
LOAD_TEST_LOG_DIR=./load-test-logs \
./scripts/load-test.sh
```

The test retains one diagnostic log per camera as `cam_NN.log` in `LOAD_TEST_LOG_DIR` and exits unsuccessfully if a reader fails. For a longer soak, use a larger positional duration, for example `./scripts/load-test.sh 600`.

While it runs, inspect the Pi separately:

```sh
docker stats --no-stream
vcgencmd get_throttled
docker compose ps
```

`get_throttled=0x0` means the Pi has not reported present or historical under-voltage or thermal throttling since boot. Investigate power, cooling or network issues if readers fail or containers restart.

## Performance model, join latency and loop seam

This design performs packet copying in four lightweight publishers (two main, two low-bitrate substream) and proxy/fan-out work in MediaMTX. It performs **zero video encodes** at runtime. One hundred idle public paths (`cam_01`..`cam_50` and `cam_01_low`..`cam_50_low`) do not consume the resources of per-camera FFmpeg processes; their on-demand proxies become active only when clients read them.

With one viewer on each main camera (`cam_01`..`cam_50`), the prepared bitrates repeated 25 times each produce approximately **46 Mbit/s of media payload** leaving the Pi, before RTSP/RTP/TCP overhead. By contrast, one viewer on each low-bitrate substream (`cam_01_low`..`cam_50_low`, ~298–312 kbps video-only each) produces approximately **15 Mbit/s of media payload**—roughly a two-thirds bandwidth reduction for constrained links, mobile clients, or high-density grid walls. The precise bitrate can vary slightly with the installed x264 version. MediaMTX also moves comparable traffic through the loopback interface while aliases are active. Extra viewers add roughly the selected asset's bitrate per viewer, so capacity should be validated for the actual number of clients. The workload is primarily network I/O and packet handling rather than H.264 encoding, which is why it fits the Pi 5 substantially better than per-camera transcoding containers.

Both stream tiers use a closed one-second keyframe interval (15 frames at 15 fps for main; 10 frames at 10 fps for low-bitrate substreams). A newly connected decoder should therefore receive an independently decodable frame within about one second, avoiding the 12-17 second startup delay in the original recordings. This is achieved by the one-time preparation step; runtime transcoding remains deliberately excluded from this Pi-optimized setup.

Each prepared file starts on a closed keyframe, and validation includes the final-to-first loop seam in the keyframe-gap limit (1.2 seconds for main, 1.0 second for low-bitrate substreams). FFmpeg's `-stream_loop` still joins finite MP4 timelines, so clients can observe a timestamp adjustment at that seam even though decoding remains independently restartable. The 75-second load test crosses both roughly one-minute file boundaries and must be used to confirm that downstream readers remain connected.

## Security and LAN scope

This configuration is intended for a trusted LAN. It does not configure authentication, TLS or per-camera authorization, and the published ports allow any reachable client to consume streams. Do not expose them directly to the public internet or configure router port forwarding. Prefer binding `CAMERA_BIND_IP` to the Pi's LAN address, restrict access with the host/network firewall, and use a VPN or authenticated reverse proxy when access is needed from outside the LAN.
