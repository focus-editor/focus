# Focus

A simple editor whose goal is to get out of your way and let you do work.

This editor is for people who value simplicity, are sensitive to input latency and do not require heavy language support in their editor.

![focus-0 3 0](https://github.com/focus-editor/focus/assets/119373822/49a80c5a-f24a-469e-bbbb-88c315f9b391)

## Quick start

Basic information can be found here https://focus-editor.dev/docs.html

NOTE: if you are on a newer macOS you may have to run `xattr -d com.apple.quarantine /Applications/Focus.app` in order to be able to run the editor, until we are able to sign the executable.


## Official Discord server

https://discord.gg/eSXquAzTmW


## How to compile

`$ jai first.jai - release`

(NOTE: it's `- release`, not `-release`)

Minimum Jai version: `0.3.003` (the language is currently in closed beta, but it will definitely be released in 2027)

**On Linux, build a package:**

```sh
jai first.jai - release package=deb
jai first.jai - release package=rpm
```

Packages are written to `build_release/` as `focus-<version>-x86_64.deb` or `focus-<version>-x86_64.rpm`.

**With Docker**, run from the repo root and replace `/opt/jai` if needed:

```sh
# DEB (Ubuntu 22.04 base)
docker buildx build --platform linux/amd64 -f packaging/Dockerfile \
  --build-context jai=/opt/jai --output type=local,dest=build_release .

# RPM (Fedora 44 base)
docker buildx build --platform linux/amd64 -f packaging/Dockerfile \
  --build-context jai=/opt/jai --build-arg BASE=fedora:44 --build-arg FORMAT=rpm \
  --output type=local,dest=build_release .
```

If Docker's bridge network can't reach package repositories on Linux, add `--network=host --allow=network.host`.

**On macOS:**

1. Install full Xcode and select it with `xcode-select`. Focus requires macOS 10.14 or later on Intel with a Mac2-family Metal GPU, or macOS 11 or later on Apple Silicon.

2. To avoid multiple security warnings like [in these screenshots](https://github.com/focus-editor/focus/issues/6#issuecomment-1531240978):
> "freetype.dylib" cannot be opened because the developer cannot be verified. macOS cannot verify that this app is free from malware.

... run the following command:

`xattr -d -r com.apple.quarantine /path/to/your/jai/distribution`

3. On Apple Silicon with Rosetta installed, run `/path/to/jai-macos first.jai - release universal` to create `Focus-<version>.dmg` in the repository root. This DMG runs natively on both Apple Silicon and Intel.

    For a single-architecture DMG, run `/path/to/jai-macos first.jai - release`. It creates `Focus-<version>-Apple.dmg` on Apple Silicon or `Focus-<version>-Intel.dmg` on Intel. To build just the Intel DMG on Apple Silicon, prefix the command with `arch -x86_64`.


## Disclaimer

The editor is in beta. This means you may encounter some bugs here and there, and not all wrinkles have been ironed out yet.


## Limitations

- Only 64-bit systems are supported, Windows 8+, Linux (WIP), macOS (WIP).
- This editor is not designed for editing very large files (it is expected that editing might start lagging upwards of 100K LOC). 2GB files is a hard limit right now.
- Multi-codepoint Unicode symbols are not supported.
- Currently only RGB monitor panels are supported. If your text looks funny or blurry, please open an issue.


## Acknowledgements

- The editor was made possible by the fantastic Jai programming language by [Jonathan Blow](https://en.wikipedia.org/wiki/Jonathan_Blow).

- The editor was inspired by [Jamie Brandon's blog post](https://www.scattered-thoughts.net/writing/focus-intro/). Nothing other than the name was borrowed from his editor - the name was just too good.

- A special thanks to the two early adopters who helped to make the editor more robust and more enjoyable to use: [@cookednick](https://github.com/cookednick) and [@ustance](https://github.com/ustance).

- The editor uses [SDL3](https://wiki.libsdl.org/SDL3/FrontPage) for cross-platform compatibility.

- The default font [FiraCode](https://github.com/tonsky/FiraCode) is created by [Nikita Prokopov](https://github.com/tonsky).

- Icons - [Font Awesome](http://fontawesome.io) by Dave Gandy.

- If not for VSCode's annoying "restart to apply the latest update" notifications every other day, this editor might never have been created.
