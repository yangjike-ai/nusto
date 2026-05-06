# Contributing

Thanks for helping Nusto improve.

Good contributions are small, reproducible, and aligned with the product goal:
make long-running AI coding sessions easier to understand without turning the
terminal into a noisy dashboard.

## Before Opening a Pull Request

- Start with an issue or short design note for larger changes.
- Keep patches focused.
- Include screenshots for UI changes.
- Include tests when changing behavior.
- Run the relevant XCTest target before submitting.

## Local Build

```sh
git submodule update --init --recursive
./scripts/setup.sh
xcodegen generate
open nusto.xcodeproj
```

`scripts/setup.sh` requires Zig because it builds `GhosttyKit.xcframework` from
the Ghostty submodule.

## License

By contributing, you agree that your contribution is licensed under
AGPL-3.0-or-later.
