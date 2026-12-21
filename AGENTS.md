# Scope and layout

Work on the Ruby DCP inspector: `dcp_inspect`, `lib/dcp_inspect/`, `xsd/`, related tests and documentation. Leave unrelated repository tools alone.

- `VERSION`: shared release version for CLI, library, fullscreen UI, and reports; currently `1.2026.12.20.1`.
- `dcp_inspect`: standalone entry point; `lib/dcp_inspect.rb`: library loader.
- `application.rb` and `cli/`: CLI lifecycle, options, dependency checks, logs, exports, exit status.
- `inspector.rb`, `configuration.rb`, `result.rb`, `engine/`: public Ruby API; Native runs in-process, Subprocess runs the CLI.
- `inspection/runtime.rb` and `inspection/orchestrator.rb` run discovery, package validation and summary reporting. `inspection/composition_inspection.rb` handles CPL and reel checks. `inspection/mxf_tools.rb` wraps asdcplib.
- `inspection/composition_audio_inspection.rb` selects reel and programme windows. `inspection/composition_audio.rb` supervises FFmpeg and cleans up pipes and child processes.
- `inspection/findings.rb` collects ordered messages. Associate new findings with the relevant model object when available so the fullscreen UI can prioritize them.
- `model.rb`: packages, AssetMaps (AM), PackingLists (PKL), CompositionPlaylists (CPL), reels, assets, check events.
- `ui.rb`: console logging and fullscreen (`--tfs`) interface. `xml/`, `crypto.rb`, and `filesystem_walker.rb`: parsing/schema resolution, signature verification, discovery.

Paths above are relative to `lib/dcp_inspect/` unless stated otherwise.

# Installation and dependencies

Use Ruby with OpenSSL support; development is tested on Ruby 3.4.6. Install runtime gems and development tools:

```sh
gem install nokogiri ttfunk base64
gem install rake minitest
```

Install asdcplib CLI tools and FFmpeg through the host's package/build setup and put them on `PATH`. `asdcp-info` is required; audio analysis also requires `ffmpeg` with the `ebur128` and `astats` filters. Embedded subtitle extraction uses `asdcp-unwrap`. Optional `fd`/`fdfind` accelerates discovery; Ruby traversal is the fallback.

Run from the checkout, or deploy `dcp_inspect`, `lib/`, `VERSION`, and `xsd/` together, preserving their relative layout. The distribution is a standalone executable plus library files.

```sh
./dcp_inspect --version
./dcp_inspect --nh --na /path/to/DCP  # skip hashing and audio analysis
./dcp_inspect --tfs /path/to/DCP
```

Use `ruby -Ilib` and `require 'dcp_inspect'` for the Ruby API. `--dump-result` exports the full result; `--dump-model` exports the inspection graph.

# Behavior to preserve

- Discover SMPTE/Interop DCPs recursively; validate AM/PKL/CPL XML, asset availability and hashes, composition consistency, signatures/certificates, and DCSubtitle resources. Record invalid XML and continue inspection where possible.
- Keep meaningful nonzero exit statuses. Interruptions must restore the terminal, close audio pipes, reap audio subprocesses, and preserve requested partial logs.
- Asset completeness and validation success are separate. Every CPL error must count toward its validation status. Preserve each PKL's declaring AssetMap even when lookup dictionaries are merged.
- Malformed identifiers and missing namespaces must allow inspection of other entries and packages. Report zero-byte files independently of hash and schema checks.
- Share inspection defaults through `Configuration`. Keep log destinations, result export and debugger switches on `CLI::Options`. Ruby callers use `Result#payload` for the full result.
- Fullscreen mode redraws on resize; small terminals expose every panel through Tab. Findings prioritizes the selected tree item's messages and retains all others. During inspection, `q` requires confirmation; after completion it exits directly.

# Schemas and verification

`xsd/` is the authoritative, relocatable schema store. Keep filenames, `catalog.xml` namespace mappings, and `MANIFEST.sha256` consistent. It includes SMPTE/Interop infrastructure, XML Signature, KDM-family schemas, and ST 428-7 subtitle schemas for the 2007, 2010, and 2014 DCST namespaces. The inspector selects the matching schema for extracted SMPTE subtitle XML.

```sh
ruby -Ilib -S rake test
ruby -Ilib -S rake xsd:check
# Only after intentional schema/catalog changes:
ruby -Ilib -S rake xsd:manifest
```

Set `DCP_INSPECT_TEST_DCP` to a known-good package to enable the optional real-DCP integration test. Use temporary copies for destructive cases. Exercise terminal interactions in a PTY when changing the UI.

Check `git status` before changes. Make distinct local commits for distinct changes; do not push unless requested.
