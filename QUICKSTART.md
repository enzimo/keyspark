# Quickstart

## Prerequisites
- Zig 0.17.0
- macOS 14+ with Xcode or Command Line Tools (for Mac `.app` builds)
- Python 3.9+ (for the personal-details checker and optional sync server)

## Setup
```sh
git config core.hooksPath .githooks
git config user.email   # verify this is your GitHub noreply address
```

## Run
```sh
zig build test          # run unit, panel, ranking, and integration tests
zig build run           # build and launch Keyspark directly from the terminal
zig build app           # build zig-out/Keyspark.app for /Applications
```

## Verify
```sh
zig build test --summary all
python3 -m unittest discover -s tests -p "test_check_personal_details.py" -v
python3 scripts/check_personal_details.py
```

## Common Variants
```sh
python3 server/test_nanolight_sync.py    # test the optional private sync server
zig build bench                          # run ranking benchmarks (after performance port)
VERSION=0.3.0 sh macos/package.sh        # build signed Mac app and DMG
```
