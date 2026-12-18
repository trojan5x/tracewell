<p align="center">
  <img src="docs/images/splash.png" alt="Tracewell" width="860">
</p>

<h1 align="center">Tracewell</h1>

<p align="center">
  <b>Words or images in. Editable SVG out.</b><br>
  A native Mac app that turns a description or a picture into clean vector artwork,<br>
  entirely on your Mac. No account, no uploads, no API keys.
</p>

<p align="center">
  Apple Silicon · macOS 15+ · Apache-2.0
</p>

---

Type *"a pelican riding a bicycle"* and Tracewell paints it with a local image model, then traces that painting into an SVG made of real, editable shapes. You can also start from your own image, or give both words and an image to restyle it. You watch the SVG draw itself, shape by shape, as the model writes it.

<p align="center">
  <img src="docs/images/drawing.gif" alt="Tracewell painting a pelican on a bicycle, then drawing it as SVG shape by shape" width="860">
</p>

## Why Tracewell

- **Real vectors, not auto-traced blobs.** Tracing is done by [Unlimited-SVG](https://github.com/baidu/Unlimited-SVG), a model that writes SVG code the way a designer would: named groups, clean paths, flat fills. Open the result in Figma or Illustrator and every shape is there to edit.
- **Private by design.** Both models run on your Mac with Apple's [MLX](https://github.com/ml-explore/mlx). Nothing you type or drop in leaves the machine.
- **One input for everything.**
  - Words only: Tracewell paints an image, then traces it.
  - An image only: it traces the image as it is.
  - Words and images: your images guide the painting (as the subject or as a style), then it's traced.
- **Made to be watched.** The painting forms under an engraved texture, then a pen traces each shape's outline, dips into the shape's colour and lets it spread.
- **Fixes its own misses.** The tracer sometimes drops a piece, like a tail or a white muzzle. After every trace, Tracewell compares the SVG with the source. If something looks missing, one click traces just those areas and fits them in.
- **Finds things later.** Every result is kept in History and named on-device with Apple Intelligence (macOS 26+), so searching "helmet" finds the cat on the bike.
- **Works with your AI agents.** Claude Code, Cursor, Codex and any other MCP client can draw with Tracewell and save SVGs straight into a project.

## Screenshots

| Describe it, add an image, or both | Done: save, export, or compare with the painting |
|---|---|
| <img src="docs/images/compose.png" alt="Compose screen with a prompt and the History strip"> | <img src="docs/images/done.png" alt="Done screen with a before and after split"> |

**Fix missing pieces.** The tracer sometimes leaves something out. Tracewell spots it and patches just those areas:

<img src="docs/images/fix.png" alt="Source image, a trace missing the tail and muzzle, the areas Tracewell flagged, and the result after Fix it">

## Get started

### Requirements

- A Mac with Apple Silicon (M1 or later)
- macOS 15 or later. Naming with Apple Intelligence needs macOS 26.
- About 13 GB of free disk space for the models and their runtimes
- 16 GB of memory or more is recommended. A run peaks at about 6 to 7 GB.

### Download

1. Download the latest `Tracewell-<version>.dmg` from the [Releases page](../../releases/latest).
2. Open it and drag **Tracewell** into **Applications**.
3. Open Tracewell from Applications. It's signed and notarized by Apple, so it opens like any other app.

The models aren't in the download. Tracewell fetches them on first launch (see below), so the DMG itself is small.

### Build from source

You need Xcode 26 or later (for the macOS 26 SDK).

```bash
git clone https://github.com/trojan5x/tracewell.git
cd tracewell/app
./build.sh
open dist/Tracewell.app
```

The app is written to `app/dist/Tracewell.app`. Drag it into Applications to keep it.

### First launch

Tracewell walks you through setup. It downloads two models and their runtimes, about 10.5 GB:

| | Model | Size |
|---|---|---|
| **Painter** | [FLUX.2 \[klein\] 4B](https://huggingface.co/black-forest-labs/FLUX.2-klein-4B) by Black Forest Labs, 4-bit build for [mflux](https://github.com/filipstrand/mflux) | 4.6 GB |
| **Tracer** | [Unlimited-SVG](https://huggingface.co/baidu/Unlimited-SVG) by Baidu, 8-bit [MLX conversion](https://huggingface.co/Xylolabs/Unlimited-SVG-MLX-8bit) by Xylolabs | 3.9 GB |

Every file is pinned to a fixed commit and checked against its SHA-256 before it's used. If you already have the models, choose **Other ways to get started** and point Tracewell at them instead. The Painter is optional: without it, Tracewell traces images but can't paint from words.

## Using Tracewell

1. **Describe it, add an image, or both.** Drop, paste or open up to 4 images (⌘O).
2. **Pick a look:** Flat illustration, Icon, Line art, Sticker, or No style. Each look keeps the painting simple, with one subject, a few flat shapes and a plain background, because simple images trace into clean, short SVGs.
3. **Pick a detail level:** Quick (512 px, about 8 s), Standard (768 px, about 16 s) or Detailed (1024 px, about 25 s).
4. **Generate** (⌘↩). Watch it paint, read the image and draw the SVG.
5. **Keep it.** Save the SVG, export a PNG at 1×, 2× or 4×, or copy the code. Every result is also saved automatically to `~/Pictures/Tracewell` and to History.

**Not quite right?**
- **Trace again** (⇧⌘R) keeps the painting and redoes only the SVG.
- **Paint again** (⌘R) starts over with a new image.
- **Fix it** (⌥⌘F) appears when parts of the source look missing from the SVG. It traces just those areas and fits them in, and Undo puts the previous SVG back.
- If a long drawing hits the token limit, everything drawn so far is kept, and you can continue with more tokens, up to 100,000.

<details>
<summary><b>Keyboard shortcuts</b></summary>

| Action | Keys |
|---|---|
| Generate or trace | ⌘↩ |
| Stop | esc or ⌘. |
| Add an image | ⌘O, or paste with ⌘V |
| Paint again / new seed | ⌘R |
| Trace again, keeping the painting | ⇧⌘R |
| Fix missing pieces | ⌥⌘F |
| Save SVG | ⌘S |
| Export PNG | ⇧⌘E |
| Copy SVG code | ⌥⌘C |
| History | ⌘Y |
| Search history | ⌘F |
| Settings | ⌘, |

</details>

## Use it from your AI agent (MCP)

Tracewell includes an MCP server, so coding agents can make SVGs for your projects. In the app, click **Connect your AI agents** in the title bar for the exact setup for each agent. For Claude Code:

```bash
claude mcp add --scope user tracewell -- /Applications/Tracewell.app/Contents/MacOS/Tracewell mcp
```

Then ask something like *"Use Tracewell to draw a coffee cup icon and save it in ./assets"*.

| Tool | What it does |
|---|---|
| `draw` | Words to SVG: paints, then traces. Options: `look`, `speed`, `shape`, `references` (up to 4 local images, as a `subject` or a `style`), `seed`, `max_tokens`, `save_to`, `include_svg`. |
| `trace` | An image file to SVG, nothing repainted. Options: `kind` (diagram, illustration, photo) or `temperature`, `seed`, `max_tokens`, `save_to`, `include_svg`. |
| `history` | Search earlier results by name, prompt or the parts in a drawing. |

Each result returns the saved SVG's path, a 512 px PNG preview the agent can look at, and stats.

- **Local only:** `Tracewell mcp` is a small stdio relay. It talks to the running app over a Unix socket that only your user can open, and nothing listens on the network.
- **Opens on demand:** if Tracewell isn't running when an agent asks for a drawing, the relay opens it in the background.
- **Shared queue:** agent runs share the same models, naming and History as your own, one drawing at a time. History marks them "by Claude Code", or whichever agent asked.

## How it works

```mermaid
flowchart LR
    W[Your words] --> P[Painter<br/>FLUX.2 klein 4B<br/>via mflux]
    R[Reference images] -.-> P
    I[Your image] --> T
    P --> T[Tracer<br/>Unlimited-SVG<br/>via MLX]
    T --> S[SVG]
    S --> C{Pieces<br/>missing?}
    C -- yes, on request --> F[Trace just those<br/>areas and blend in]
    F --> S
```

- **The app** is native SwiftUI. The artwork plate, with its live drawing and before/after split, is a small HTML canvas inside the app. The engraved texture is a Metal shader.
- **The engine** (`engine/server.py`) is a local HTTP server on 127.0.0.1 that the app starts and stops. It keeps the Tracer in memory and streams the SVG as it's written. The Painter runs as a separate process for each image, so its memory is freed after every painting.
- **Runtimes are private to Tracewell.** It installs its own pinned copies of [uv](https://github.com/astral-sh/uv) and Python 3.12 into `~/Library/Application Support/Tracewell`, with every package hash-checked. Your own Python setup is never touched.
- **Fix missing pieces** renders the SVG and the source onto a 256 × 256 grid and finds areas where the source has content the SVG doesn't. On request, it traces up to 3 crops around those areas, maps them back into the SVG under a soft mask, and keeps a patch only if it brings the SVG closer to the source.

### Performance

Measured on a MacBook with an M5 and 24 GB of memory:

| Prompt | Paint | Read | Draw | Peak memory |
|---|---|---|---|---|
| "a rocket", Icon, Standard | 17 s | 4 s | 457 tokens at ~109 tok/s | 6 GB |
| "a cute cat wearing a helmet riding a bicycle", Sticker | 12.5 s | 2.8 s | 2,927 tokens in 22 s | 6.6 GB |

Detailed illustrations can take a few minutes to draw. Tracewell has only been tested on this one machine so far, so reports from other Macs are very welcome.

## Known limitations

- **The tracer is imperfect.** It sometimes drops or misplaces a shape, differently on each run. *Fix it* and *Trace again* help.
- **Busy images make long SVGs.** Photos and detailed scenes can run to tens of thousands of tokens and several minutes. Past 32,768 tokens, the model is beyond its training length and may drift.
- **No content filter.** The Painter generates whatever it's asked for. Use it responsibly.
- **Not on the Mac App Store.** Tracewell installs and runs Python, which App Store rules don't allow, so it's distributed as a direct download.

## Development

| Path | What's there |
|---|---|
| `app/Sources/Tracewell/` | The SwiftUI app |
| `app/Resources/canvas.html` | The artwork plate: live drawing, pen and before/after split |
| `app/Resources/locks/`, `models.lock.json` | Pinned Python packages and model files, with hashes |
| `app/build.sh`, `app/release.sh` | Build the app; build, sign and notarize a DMG |
| `app/scripts/` | Regenerate the icon, the model lock and the third-party notices |
| `engine/server.py` | The local engine that runs both models |

**Test a first-run install** without touching your own setup:

```bash
open -n --env TRACEWELL_ROOT=/tmp/tracewell-fresh app/dist/Tracewell.app
```

Everything that copy writes (runtimes, models, history, settings) goes under that folder. Delete the folder and run `defaults delete app.tracewell.mac.test` afterwards.

**Run the engine on its own** for debugging. Set up the models and environments in the repo first:

```bash
uv venv .venv-mlx --python 3.12
uv pip install --python .venv-mlx/bin/python -r app/Resources/locks/svg.txt
.venv-mlx/bin/hf download Xylolabs/Unlimited-SVG-MLX-8bit --local-dir models/Unlimited-SVG-MLX-8bit

uv venv .venv-image --python 3.12
uv pip install --python .venv-image/bin/python -r app/Resources/locks/image.txt
.venv-image/bin/hf download mflux-community/flux2-klein-4b-mflux-q4 --local-dir models/flux2-klein-4b-mflux-q4

.venv-mlx/bin/python engine/server.py
```

If the checkout is under `~/Projects`, `~/Developer`, `~/Code` or a similar folder, setup finds these models and environments on its own and skips the download. Anywhere else, use **Locate on this Mac…** during setup.

<details>
<summary><b>Updating pinned downloads</b></summary>

1. Update `.venv-mlx` and `.venv-image`, and test.
2. Regenerate the locks:
   ```bash
   uv pip freeze --python .venv-mlx/bin/python > /tmp/svg.in
   MACOSX_DEPLOYMENT_TARGET=15.0 uv pip compile /tmp/svg.in --generate-hashes \
     --python-version 3.12 --python-platform aarch64-apple-darwin -o app/Resources/locks/svg.txt
   ```
   Do the same for `image`.
3. For a new model commit, regenerate `models.lock.json` with `app/scripts/make_models_lock.py`.
4. Change the versions in `app/Sources/Tracewell/Pins.swift`.
5. Refresh the notices:
   ```bash
   python3 app/scripts/make_notices.py .venv-mlx/bin/python .venv-image/bin/python
   ```

</details>

<details>
<summary><b>Making a release</b></summary>

You need an Apple Developer Program membership and a *Developer ID Application* certificate. Store notarization credentials in the keychain once, either with an App Store Connect API key (Users and Access → Integrations, Developer role):

```bash
xcrun notarytool store-credentials tracewell-notary --key AuthKey_<KEYID>.p8 --key-id <KEYID> --issuer <issuer-id>
```

or with an app-specific password:

```bash
xcrun notarytool store-credentials tracewell-notary --apple-id <your Apple ID> --team-id <TEAMID>
```

Then for each release:

```bash
cd app
DEVELOPER_ID="Developer ID Application: <Name> (<TEAMID>)" VERSION=1.0.0 BUILD=1 ./release.sh
```

This builds with the hardened runtime, notarizes and staples the app, packs it into `dist/Tracewell-<version>.dmg`, then signs, notarizes and staples the DMG too, checks both with Gatekeeper and writes a SHA-256 checksum next to it. It stops with Apple's log if a submission is rejected. Without `DEVELOPER_ID`, it stops after an unsigned DMG that only opens on the Mac that built it.

Upload the DMG and its `.sha256` file to a new GitHub release.

</details>

## Contributing

Issues and pull requests are welcome. Results from Macs other than an M5 with 24 GB are especially useful: speed, peak memory, and whether setup went smoothly. When reporting a problem, attach the engine log from `~/Library/Application Support/Tracewell/Logs/engine.log`.

## Acknowledgements

Tracewell stands on the work of:

- [Unlimited-SVG](https://github.com/baidu/Unlimited-SVG) by Baidu (MIT), and its [MLX conversion](https://huggingface.co/Xylolabs/Unlimited-SVG-MLX-8bit) by Xylolabs (MIT)
- [FLUX.2 \[klein\] 4B](https://huggingface.co/black-forest-labs/FLUX.2-klein-4B) by Black Forest Labs (Apache-2.0), and its [4-bit build](https://huggingface.co/mflux-community/flux2-klein-4b-mflux-q4) by the mflux community (Apache-2.0)
- [mflux](https://github.com/filipstrand/mflux), [MLX](https://github.com/ml-explore/mlx) and [mlx-vlm](https://github.com/Blaizzy/mlx-vlm) (MIT)
- [uv](https://github.com/astral-sh/uv) by Astral (MIT or Apache-2.0)

Tracewell doesn't bundle any of them. It downloads them from their publishers during setup, and each runs under its own licence. The full list, including every Python package, is in [`app/Resources/ThirdPartyNotices.txt`](app/Resources/ThirdPartyNotices.txt).

## License

Tracewell is licensed under the [Apache License 2.0](LICENSE). See [NOTICE](NOTICE).
