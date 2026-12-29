# What two samples share

Not part of the [SDK](../../sdk/README.md) and not a sample of its own; CC0 1.0 like the samples. [hello-game](../hello-game/README.md) and [chip8](../chip8/README.md) build it from here.

| File | What it is |
|---|---|
| `ask-replace.c`, `ask-replace.h` | A sample screen; draw your own for a shipped game. The question both samples ask about a save that could not be loaded: "keep it", which has the focus, or "start again and replace it" (SDL 3) |
| `drive-question.h` | Plays a whole sample without a screen and answers its question with a virtual controller and with keys. The samples' own tests use it |
