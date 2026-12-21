# dcp_inspect

[dcp_inspect](https://github.com/wolfgangw/digital_cinema_tools_distribution/wiki/How-to-use-Digital-Cinema-Tools#wiki-dcp-inspect) is a tool for deep inspection and technical validation of digital cinema packages (DCP, SMPTE and Interop). This includes integrity checks, asset inspection, schema validation, signature verification and certificate checks, and composition summarization. Basically anyone who needs to establish the validity of a digital cinema package can put [dcp_inspect](https://github.com/wolfgangw/digital_cinema_tools_distribution/wiki/How-to-use-Digital-Cinema-Tools#wiki-dcp-inspect) to good use.

See [Examples](https://github.com/wolfgangw/backports/wiki/Example-output-from-dcp_inspect) for some of the things it does. Also see [How to use Digital Cinema Tools](https://github.com/wolfgangw/digital_cinema_tools_distribution/wiki/How-to-use-Digital-Cinema-Tools).

# Usage examples

        dcp_inspect --help
        dcp_inspect <path to directory>
        dcp_inspect <path to directory> --no-hash --no-audio-analysis
        dcp_inspect <path to directory> --nh --na
        dcp_inspect <path to directory> --as-asset-store --hash-limit <limit> --logfile <path>

Overlong logfile basenames are recovered to a shorter, path-derived name in the
requested directory, and the actual destination is reported. Recovery protects
existing files; append mode reuses its deterministic shortened name. Other
requested log destinations are still attempted if one fails. Unusable directory
paths remain explicit failures, and saving partial logs preserves the original
interruption/failure status.

The final report shows elapsed inspection time as `HH:MM:SS`. An interrupted
inspection exits with status 18 after terminal and audio cleanup. Any requested
logfiles receive the report collected up to that point if they can be written.

## Metadata validation

Missing document namespaces and missing or empty IDs are validation errors.
Inspection continues with the remaining usable entries and packages. A CPL
without a usable identity stays under its listed ID with a failed check.
Ordinary validation errors produce exit status 1 and still allow `--dump-result`
to write the report.

An empty mapped asset is an error even if the PKL declares zero bytes and its
hash matches. This check also runs with `--nh` and `--no-schema`.

Quick inspection (`--nh --na`) still compares any CPL asset hash with its PKL
declaration and checks PKL types against observed XML, MXF, font, or PNG content.
Hash comparisons use the containing PKL by default; `--as-asset-store` also
compares declarations from the combined store. These checks do not replace
file-content hashing. In asset-store mode packages share asset lookups. Each
PKL remains linked to its declaring AssetMap in the tree and JSON exports.

Use `--np` (or `--no-png-hash`) to skip hashes for standalone PNG subtitle
assets while continuing to hash other assets. PNGs are identified by their file
signature, regardless of filename. Each skipped hash gets a hint and a
structured `skipped` result, plus a count in the final report. Presence, size,
declared type, required hash metadata, and subtitle/resource checks still run.
This does not skip the hash of an MXF containing embedded PNG resources.
`--nh` takes precedence; with `--hl`, PNG skips are counted separately from
size-based skips. The Ruby API exposes `Configuration.new(skip_png_hashes: true)`.

Hash progress updates reflect the progress of each read instead of replaying
every percentage crossed, avoiding 100 redraws per small asset. Hashing remains
sequential; parallel read performance depends on the delivery medium.

Identical nonempty ContentTitleText values on distinct CPL UUIDs produce a
single advisory hint naming the compositions, also attached to each CPL in the
structured model. Re-encountering one CPL through multiple PKLs does not count
as a duplicate; title case and whitespace are preserved for comparison.

The inspector checks duplicate asset IDs within an AssetMap or PackingList and
duplicate reel IDs within a CPL. Reuse of an asset across reels or compositions
is permitted. Edit rates are compared as rational numbers, picture FrameRate is
checked separately against the MXF sample rate, and an omitted Duration defaults
to IntrinsicDuration minus EntryPoint. Large durations remain reportable without
overflowing timecode formatting. MPEG2 does not require JPEG2000 decomposition
metadata.

For filesystem DCPs, the inspector checks one volume and one chunk per asset
under SMPTE ST 429-9:2014 and the MPEG Interop Package Constraints. It checks
chunk paths, volume indices, offsets and lengths before inspecting the mapped
files. A multi-chunk asset receives a legacy segmentation Hint. When the mapping
cannot identify the complete file, its size, hash and content remain unchecked.
A conflicting Length on an otherwise resolved asset still permits PKL hash verification.

Picture-rate findings distinguish JPEG2000 cinema delivery from legacy Interop
MPEG2 (24 or 24000/1001 fps). Fractional JPEG2000 video rates are reported as
cinema-delivery compatibility errors, even when CPL and MXF metadata agree.
Rates are compared as exact rationals and displayed with a decimal approximation
where useful. Stereo sample rates are checked against twice the per-eye edit
rate. SMPTE baseline checks use ST 429-2:2023; additional-frame-rate, HFR and
archival profiles outside that baseline are explicitly left unchecked, with a
compatibility hint. Interop integer-rate extensions similarly require explicit
target-system support. These findings do not change asset completeness.

ScreenAspectRatio is compared with JPEG2000 stored dimensions as an advisory
check, allowing conventional two-decimal rounding. SMPTE rational and standard
Interop decimal declarations are understood; custom Interop scopes are left
unchecked. MPEG2 uses its MXF display aspect ratio rather than assuming square
pixels. These hints do not claim to measure active picture or black padding.

MainMarkers are inspected as timeline metadata. Reports include their reel,
native offset, and composition position where the timeline is known. Validation
covers standard labels, duplicate active standard markers, offsets, ordering,
and composition/credits boundaries. Custom label scopes are retained without
imposing the standard vocabulary. Both last-frame and end-boundary duration
conventions are accepted; markers trimmed by EntryPoint/Duration are retained
but excluded from composition ordering checks. Structured marker records appear
in the composition's `markers` check details in result/model exports.

For signed CPLs and PKLs, the Signer's issuer name, serial number, and optional
subject name are compared with the signing certificate. Identity mismatches are
validation errors even when the cryptographic signature itself verifies.

SMPTE CommonNames follow ST 430-2:2017 clauses 5.3.4 and 6.2(8): one
PrintableString CN in subject and issuer, a leftmost-period separator, a nonempty
entity name, and case-sensitive roles made of letters separated by single
spaces. Leaf certificates require a role; the CPL/PKL content-signing context
requires `CS`, but permits additional roles (including unfamiliar ones).
SMPTE CA role naming contrary to informative Annex A receives a hint; the
historical Interop CA rule remains an error. Interop leaf policy is unchanged.
Malformed or missing names are reported without aborting inspection.

For encrypted, signed CPLs, the separate `dci_content_authenticator` check looks
for a **CS-only certificate anywhere in the signer chain**, as required by DCI
DCSS 1.5 §9.4.3.5(4)(a). No candidate is a DCI compatibility error. A candidate
only establishes role eligibility: **KDM binding is unchecked**, because the CLI
does not inspect KDMs. This exclusivity rule is not applied to plaintext CPLs
or PKLs. Missing/unusable chains leave eligibility unchecked. The `signature`
check details independently expose cryptographic verification, certificate
compliance, and Signer identity; role errors do not become signature-math errors.
Certificate compliance here does not assert external trust or revocation status.

## XML encoding and declarations

The inspector checks the source bytes even with `--no-schema`. AssetMaps,
PKLs, CPLs and SMPTE timed text require UTF-8. Interop DCSubtitle also accepts
UTF-16 with a byte order mark. Invalid byte sequences, conflicting encoding
declarations and inconsistent byte order marks produce errors.

For SMPTE PKLs, CPLs and timed text, the inspector reports ST 429-17 guidance
as hints because the XML namespace alone does not establish the applicable
edition. These checks cover the declaration, UTF-8 BOM, standalone attribute,
DTD markup, CDATA and namespace prefixes. AssetMaps and Interop documents
follow their own specifications. For CineCanvas subtitles, missing declarations,
missing encoding attributes and lowercase encoding names produce compatibility
hints.

## Naming and subtitles

ContentTitleText is parsed as a set of naming claims, preserving spelling and
case. Modern and legacy forms use a pinned ISDCF registry snapshot (2026-10-01).
Missing or ambiguous fields remain unknown. Explicit format, dimension, frame
rate, resolution, and OV/VF claims are compared with available evidence;
disagreements are hints, not substitutes for technical validation. OV/VF is
compared with membership in the declaring PKL, independently of whether an
external asset is available elsewhere in an asset store. Parsed claims and
external asset IDs appear in composition `naming` check details.

When the language field is clear, the inspector compares subtitle and closed
caption claims with the tracks referenced across the CPL. Uppercase subtitle
codes indicate rendering at playback, lowercase codes indicate burned-in text.
A language next to `CCAP` may describe the closed captions themselves.
`OCAP` and `OPNCAP` identify open captions. Only language-field suffixes count
as caption flags. An ambiguous language field produces no track mismatch hint.
The comparison uses the CPL namespace for `MainSubtitle` and the respective
extension namespaces for SMPTE `ClosedCaption` and Interop `MainClosedCaption`.

Interop DCSubtitle XML and extracted SMPTE timed text share timing, font,
resource, and content checks. These cover subtitle ordering, positive intervals,
fade durations, native timeline bounds, font IDs and glyph availability,
unexpected text outside Text/Image elements, and closed-display/stereoscopic
constraints. Spot-number discontinuities and off-center horizontal alignment
are review hints. CPL EntryPoint/Duration may trim the native subtitle timeline.
Detailed findings and resource summaries appear in composition `subtitles`
check details; subtitle errors make composition validation fail independently
of asset completeness.

A `open_captions` Hint invites review when at least three and more than 4%
of the inspected MainSubtitle Text elements have matching outer `[]`, `()`
or `//` around nonblank text. Both counts use cues overlapping the CPL playback
window for each reference. The three excerpts sample matching elements in
composition order at 25%, 50% and 75%, with positions at first visibility.
The report discloses incomplete coverage. Punctuation alone cannot establish
caption intent. This check is independent of ContentTitleText and does not
affect validation.

Interop resources resolve by their exact relative URI and must be listed in the
inspection dictionary. SMPTE XML and ancillary resources are extracted with
`asdcp-unwrap` into a private temporary directory, removed after inspection or
interruption. This runs with `--nh --na` as well. Missing `asdcp-unwrap` or
encrypted timed text produces an explicit unchecked hint. Extraction failures
are errors. Embedded XML is compared with the MXF document ID, namespace, edit
rate, and resource declarations. The inspector selects the ST 428-7 schema for the
2007, 2010, or 2014 DCST namespace unless `--no-schema` is selected; other namespaces get an explicit
schema-unchecked hint alongside semantic/resource checks.

For Interop DCSubtitle, the declared Version selects the CineCanvas 1.0 or 1.1
schema. A missing Version selects 1.0 and produces a Hint. An unknown Version
produces an Error. With schema checks enabled, the inspector also reports that
the edition is unchecked and retains matching diagnostics from both known schemas.

Standalone Interop PNG/font resources are resolved through the AssetMap and
checked even when absent from the current CPL context's PKL. Missing PKL
membership gets an ingest-compatibility hint naming the resource and PKL;
resource unavailability or invalid content remains an error. Another PKL's
listing does not hide that context-specific hint, including in asset-store mode.
Listed resources still receive the normal PKL size/hash checks. Embedded SMPTE
resources are checked against their MXF descriptor, not as separate PKL assets.

PNG inspection checks the signature, header dimensions, and size relative to
the picture where known; it does not decode pixels or validate every PNG chunk.
Font resources are parsed with TTFunk and checked for required glyphs. These
checks do not simulate subtitle rendering or establish complete application
profile conformance.

Composition summaries include content kind (and custom scope), observed PCM
channel count, sample rate and bit depth, and IAB/Atmos presence. Channel counts
describe the container; they do not imply a speaker layout. Programme loudness
is included when measured. Missing MainSound references are identified explicitly.
Sizes are reported separately for each PKL containing the CPL: available versus
declared asset bytes, including declarations missing from the AssetMap. These
are whole PKL asset totals, not trimmed composition sizes; overlapping PKLs are
not added together. The model export also retains structured `summary_details`.

Composition durations show decimal minutes alongside timecode (or exact-rate
edit-unit/seconds reporting for fractional rates). Minutes follow the CPL's
selected reel windows; invalid timelines do not receive an estimated duration.

## Media inspection and composition loudness

Unsigned SMPTE CPLs referencing encrypted essence receive a contextual signing
hint (KeyId declarations are labelled when encryption is not confirmed).
Unsigned SMPTE PKLs receive a hint when their own listed assets contain observed
encrypted essence, including packages without a CPL. These cite the DCI signing
requirements without inferring a KDM formulation or guaranteeing playback.
Present but invalid signatures retain their verification errors.

PCM channel count is reported as a container count, not an inferred soundfield.
Four-channel Interop tracks (L/R/C/LFE, including centre-only programmes) are
accepted. Odd counts receive an ISDCF delivery hint for Interop and a normative
ST 429-2 Annex A error for SMPTE; invalid counts, the supported 16-channel limit,
and declared static SMPTE channel-configuration capacity are checked separately.
Silence in unused channels is not a channel-count failure.

Use `--nj` or `--no-j2k-headers` to skip J2K codestream header inspection.
MXF descriptor checks and IAB/Atmos inspection still run. The Ruby API accepts
`j2k_headers: false`. By default, JPEG2000 inspection walks every plaintext codestream's headers and tile-part
boundaries, checking cinema profile fields, dimensions, component precision,
coding parameters, progression, and tile-part lengths against the MXF metadata.
The scanner compares wavelet decomposition levels across codestreams, stereo eyes,
and reels. It compares the COD value with MXF CodingStyleDefault when that optional
property is present. Component coding-style overrides must agree with COD on the
level count. The scanner checks that COD and each COC component override specify
the 9-7 irreversible wavelet filter. For SMPTE-labelled pictures it applies ST 429-2:2023 §10.3.3
(5 levels for 2K, 6 for 4K). Interop uses the cinema-profile ranges.
For ordinary cinema profiles the scanner checks the whole codestream against 250 Mbit/s and each 2K
component tile part (including its header) against 200 Mbit/s, converted to
whole bytes at the codestream rate. For 4K the component cap applies to the
first three tile parts. These T.800 Table A.46 limits cover cinema profiles
3 and 4 through 60 and 30 codestreams/s respectively. ISDCF P-HFR-DCP-005 instead specifies
500 Mbit/s total and for Y, and 250 Mbit/s for combined Cx/Cz. The 2K P-HFR
PictureEssenceCoding UL, stereo format and matching 48/50/60 per-eye edit
and 96/100/120 sample rates select these limits. Y is bounded by the total;
the combined chroma check needs identifiable transformed component tile parts.
The prototype defines no operational 4K P-HFR format. Unknown labels,
unsupported profiles and uncertain rates receive an unchecked finding. Size findings include the largest
observed byte count and how far it exceeds the limit. The asdcplib peak bitrate check uses the same profile rules and also runs with
`--nj`.

The SIZ profile, dimensions, image origins, tile dimensions and tile origins
are compared field by field with the MXF JPEG2000 descriptor for every inspected
codestream. Findings identify the field, declared/observed values and affected
codestream count. Missing descriptor fields and encrypted essence are explicitly
unchecked. It skips compressed packet bodies; it does not decode pixels. Coding overrides
outside the implemented subset produce an explicit partial-coverage hint.
The scanner checks marker placement, rejects RGN and packed packet headers
(PPM/PPT), and accepts optional PLT segments in tile-part headers. It checks
PLT indices, encoded lengths, and the available tile-part byte budget. Verifying
each length against the corresponding packet requires a packet-level scan.

IAB/Atmos inspection walks plaintext IAFrames and checks element boundaries,
frame metadata, bed channels, IDs, and audio-data references. Reports include
minimum/maximum bed and object definition counts across frames, with top-level
counts separately. These are observed definitions, not descriptor capacity or
simultaneously active/rendered object counts. Audio payload coding and full
application-profile conformance are not validated; unknown elements are reported
as partial coverage. Encrypted essence is explicitly unchecked.

An Info line below the composition summary counts IAB preambles matching the
mono PCM monitoring format (19.2 kHz, 16-bit little-endian). Each reel's
AuxData EntryPoint and Duration select the frames counted, including repeated
uses of a track. Recognition requires prefix `11 01 0E` or `11 01 02` and
exactly one frame's worth of samples at the IAFrame rate. This identifies the
format only. It does not verify audibility, programme content or synchronisation.
ST 2098-2:2022 §§8.1.2–3 permits an empty payload and leaves its contents
unspecified. Empty and unrecognised payloads generate no findings.

Repeated JPEG2000 and IAB findings are reported once per referenced track file,
with the number of occurrences (`Nx`) and the first and last affected MXF
codestream/frame, counted from 1 within the track file. Track-wide findings,
such as missing essence or a mismatch with the declared count, omit positions.
Where the composition timeline is known, both carry their composition position,
counted across reels from each asset's EntryPoint in the format used for
markers; positions outside EntryPoint/Duration are flagged as such. Structured
exports keep track-file positions only.

Both checks run with `--nh --na`, and their findings and summaries appear in
composition `jpeg2000` and `iab` check details in structured exports. They do not
perform active-picture detection.

Each MainSound reel line reports integrated programme loudness (LUFS), loudness
range (LU), and true peak (dBTP) over the CPL playback interval. Measurement
starts at EntryPoint and covers Duration, defaulting to the end of the asset
when Duration is absent. The bars show sample peaks of the mapped programme
channels within that same interval.

For a single reel, the composition reports the same measurement. For multiple
reels, the inspector streams their selected PCM windows in CPL order through
one continuous FFmpeg EBU R128 measurement, preserving gating across reel
boundaries. The report and structured `composition_audio` check include the
composition result.

Both measurements select the programme channels using supported MCA labels and
soundfield links or the reported channel-format mapping. HI, VI, and sync
channels are excluded. IAB is not rendered. An ambiguous mapping, unavailable
PCM, or a window shorter than the 400 ms gate gets an explicit skip reason.
Individual reels can still be measured when their formats are incompatible
across a composition. Loudness is informational. `--na` skips audio analysis.

## Ruby API

The inspection code is also available as a Ruby library for other tools.
The standalone executable and library share one inspection engine, schema
store, structured result, and TUI implementation. Add this checkout's `lib/`
directory to Ruby's load path (for example, with `ruby -Ilib`) to use it.

```ruby
require "dcp_inspect"

configuration = DcpInspect::Configuration.quick(verbosity: ["quiet"])
result = DcpInspect::Inspector.new(configuration: configuration).call("/dcp")

abort result.errors.join("\n") unless result.ok?
puts result.inspection_run.fetch("compositions").length
```

`Configuration.quick` retains schema, signature, relationship, MXF, and
subtitle inspection while disabling potentially lengthy hashing and audio
analysis. `Configuration.new` uses the full inspection defaults.

Both Ruby engines return the complete report as `result.payload`. Use
`File.write("result.json", JSON.pretty_generate(result.payload))` to save it.
Pass `dump_model: "model.json"` to save just the inspection graph.
The CLI equivalents are `--dump-result result.json` and `--dump-model model.json`.
Full-result destinations, logfile options and the interactive debugger belong
to the CLI. The Ruby configuration rejects those keywords. Fullscreen output
requires the CLI or the Subprocess engine with `tui: true` and a terminal.

### Architecture

Requiring `dcp_inspect` loads the library. The root executable starts
`DcpInspect::CLI`. The inspection pipeline discovers AssetMaps, checks packing
lists and then inspects compositions in their package context. The findings
collector keeps ordered report messages and can associate each finding with
an item in the inspection tree. XML signature verification uses Ruby OpenSSL.
FFmpeg receives the selected PCM windows through pipes.

`DcpInspect::Inspector` accepts any engine implementing `call`. The default
`DcpInspect::Engine::Native` now runs the complete inspection in-process;
`DcpInspect::Engine::Subprocess` remains available as an explicit compatibility
and parity-testing backend. XML parsing and schema resolution are isolated under
`DcpInspect::XML`, while `DcpInspect::Application` owns process-level CLI duties
such as arguments, log destinations, the dashboard, and exit statuses.

## Schema store

The `xsd/` directory is the authoritative schema store for `dcp-inspect` and
Dietrich. Its relocatable catalog includes the DCP and future KDM schema
families. After intentionally changing schemas, run `ruby -Ilib -S rake
xsd:manifest`; CI and consumers can verify the complete store with `ruby -Ilib
-S rake xsd:check`.

## Filesystem discovery

`dcp-inspect` prefers `fd` (or Debian's `fdfind`) for fast parallel traversal
and falls back to a behavior-matched Ruby walker when neither executable is
available. Both backends include hidden and ignored regular files, traverse a
symlink supplied as the discovery root, and do not follow symlinks encountered
inside that tree. Output is NUL-delimited when using `fd`, so unusual but valid
filenames remain intact.

To check an OV and VF stored on different volumes, put directory links to them
in a staging directory and run `dcp_inspect --symlinks --as-asset-store /path/to/staging`.
`--symlinks` treats immediate directory links in that staging directory as
additional discovery roots. Each target is scanned once, including packages
in ordinary subdirectories. Deeper links are skipped. When the input directory
itself contains an AssetMap candidate, its links are treated as package contents.
AssetMap paths and Interop subtitle resources must resolve within their owning
package. The asset-store option combines the discovered packages by asset UUID.

Only files named exactly `ASSETMAP` or `ASSETMAP.xml`, with that capitalization,
are AssetMap candidates. Other case variants, suffixes, backups, and partial
matches are never considered.

Compare both traversal backends on a large local tree with:

```sh
ruby benchmark/filesystem_walker.rb /path/to/discovery-root
```

# Installation

Run the standalone CLI from this checkout, keeping `lib/`, `VERSION`, and
`xsd/` alongside the root executable:

```sh
./dcp_inspect /path/to/DCP
./dcp_inspect --tfs /path/to/DCP
```

## Fullscreen inspection

Run `./dcp_inspect --tfs /path/to/DCP` in an interactive terminal. The
dashboard keeps panel boundaries steady as checks run, even when you change
focus or filter Findings. Expanding or collapsing a section redistributes
space. When inspection finishes, the three panels take over the space used
by Now and the header shows the exit status. The dashboard redraws on resize.
Small terminals show one panel at a time.

| Key | Action |
| --- | --- |
| Tab / Shift-Tab | Move forward or back through Package Tree, Compositions and Findings. |
| Space | Maximize the focused panel or restore the dashboard. Tab also works while maximized. |
| ↑ / ↓ | Select a row or scroll Findings. Page Up / Page Down moves five rows. |
| Enter | Expand or collapse a package, AssetMap, composition, marker list or individual reel. |
| `e` / `h` / `i` / `s` | Open Findings for errors, hints, information or signature information. |
| `a` | Show all categories again. |
| `q` | Leave after completion. During inspection, confirm with `y` to interrupt and save a requested partial log. Use `n`, Enter or Escape to continue. |

**Package Tree** shows the file checks and hash status. The header counts
assets by hash status. A skipped check does not count as a successful hash.
The skipped-check count in Findings covers all check types.

**Compositions** shows the title's OV/VF claim separately from the assets
available to this inspection. `EXT` means external assets are needed.
`ERR` takes precedence when a check fails. A composition can have all its
assets and still fail validation, for example with an empty `ContentTitleText`.
Each CPL's validation status reflects its own errors. Expand the CPL to see the
completeness assessment, duration, markers and programme loudness. Reel
rows show playback duration and each track's entry point. Reel loudness
covers the played interval. JPEG 2000 and IAB track checks can cover more
frames than the composition plays. Subtitle results include language,
subtitle and resource counts, and the last TimeOut when available.

**Findings** puts messages for the selected item first and keeps other
matching messages below. Counts always cover the whole inspection.
Press `i` for the selected path, run notes, summaries, media results and
destinations of saved reports. Individual successful hash checks appear
in the tree. Use `--dump-result result.json` for the full structured report.

When input or output is redirected, `--tfs` falls back to regular output.
With `--tfs --dump-model -`, the inspector writes the model to stdout and
sends log messages to stderr.

## Development checks

For development checks, run `ruby -Ilib -S rake test` and
`ruby -Ilib -S rake xsd:check`.

See [Digital Cinema Tools Distribution](https://github.com/wolfgangw/digital_cinema_tools_distribution/wiki) for an easy-to-use [Setup](https://github.com/wolfgangw/digital_cinema_tools_distribution/wiki/Setup) script. This will install everything required.

# Features

- Will find and check all DCPs in a filesystem tree

- Handles both Interop and SMPTE DCPs (and says useful things about free poetry DCPs, too)

- Checks asset integrity

- Checks timeline integrity of compositions

- Checks applicable assets against XSD (XML Schema Definitions)

- Checks and verifies signatures

- Deep-inspects compositions

    This includes composition type consistency and completeness checks.

- Inspects Interop DCSubtitle and unencrypted SMPTE timed-text XML/resources

- Reports in detail all errors encountered

See [Examples](https://github.com/wolfgangw/backports/wiki/Example-output-from-dcp_inspect). See [What's missing](#whats-missing).

# Requirements

See [Digital Cinema Tools Distribution](https://github.com/wolfgangw/digital_cinema_tools_distribution/wiki) for an easy-to-use [Setup](https://github.com/wolfgangw/digital_cinema_tools_distribution/wiki/Setup) script. This will install everything required (batteries included). Run the setup occasionally to keep up-to-date.

If you prefer manual installation you will need the following:

- [Ruby](https://www.ruby-lang.org/en/)

- [asdcplib and its cli tools](http://www.cinecert.com/asdcplib/)

- [Nokogiri, a ruby wrapper for libxml2](http://nokogiri.org/tutorials/installing_nokogiri.html)

- [dcp_inspect](https://github.com/wolfgangw/digital_cinema_tools_distribution/wiki/How-to-use-Digital-Cinema-Tools#wiki-dcp-inspect) requires xsd/ next to it.

    Clone the whole repository to put everything in place:

        $ git clone git://github.com/wolfgangw/backports.git

Run

    $ git pull

in backports to keep up-to-date.

# What's missing

- Composition metadata (CMA)
- Full naming-claim comparison with Composition Metadata Asset (CMA) fields
- JPEG2000 compressed-packet validation and deeper coding/profile checks
- Decryption-key support for encrypted timed text; additional subtitle schema editions
- IAB rendering/loudness and additional programme channel mappings
- Reassembly of legacy segmented or multi-volume deliveries

# Thank you

Thanks to Julik for the [Timecode library](https://github.com/guerilla-di/timecode) used in earlier versions.
Thanks to all the awesome people who test, provide test materials, discuss and contribute. `dcp_inspect` wouldn't be a thing without you.

Runs on linux, macOS and windows (WSL) boxes.

Wolfgang Woehl 2011-2026
