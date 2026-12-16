# Rich Gang AI — Rich Gang AI Productions

Local-first multi-agent character platform built for deterministic execution, offline resilience, and fast iteration.

> "I wasn't meant to build a chatbot — I was meant to build thrones." — Richard Lambeth, Founder & CEO

## What It Does
- **Core capability:** A 49-character AI cast/world with persistent memory, relationships, and a living Room — running on-device, private by design.
- **Architecture:** Flutter/Dart app + Rust on-device daemon (`libdaemon.so`, C-ABI FFI) + rusqlite local state + modular agent routing. Rust owns state; dream cycles consolidate memory.
- **Safety & control:** Capability checks, kill switches, fail-closed age assurance, explicit runtime boundaries.

## Try It
- RICH GANG: THE ROOM demo (18+): https://muse.ai/s/rich-gang-the-room-demo-kb6xhudxrxauxyxo/A9lFQj69_DMkAHQ6RWVci3zGCsFVhYMtJkUqEX_5YuU
- Rich Gang Wick demo (18+): https://muse.ai/s/rich-gang-wick-demo-xcxg6xhyntwjx0xw/sMpkmhdJNQXHgefXaL5jTAk8Q0PayRBupZBgby_Fz_E
- Site / showcase / founder: https://rich-gang-ai.vercel.app

## Quick Start
```bash
# Flutter app
cd flutter_app && flutter pub get && flutter test   # 154/154
# Rust daemon core
cd ../rich_gang_ai_core && cargo test
```

## Status
Active build by Richard Lambeth (Rich Gang AI Productions), Huffman, Texas. Pre-revenue; no APK/device verification yet — stated plainly, no mock data. Live demos and updates posted on Vercel and GitHub.

Contact: 33richchosen@gmail.com · Instagram @33richchosen
