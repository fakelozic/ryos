# ghost-kitty: to do

What it can do already is in the [README](README.md). Nothing here is promised, and the order is only
roughly that of how much it is missed.

## Soon

- [ ] **Links**: Ctrl and a click opens one.
- [ ] **Pasting with the middle button** what was selected last. zui can't do that yet.
- [ ] **Chinese, Japanese and Korean** from the fonts most systems have. zui can't read that kind of
      font file (CFF) yet; today only a TrueType font helps.
- [ ] **Input methods**, to type those languages. zui can't do that yet either.
- [ ] **Arabic and Hebrew** from right to left, with joined letters. Each letter stands by itself today.
- [ ] **Italic letters.** They are drawn upright today.
- [ ] **More in the test of the window** (`scripts/window_test.py`): tabs, selecting, pasting. It has the themes and the settings so far.

## Later

- [ ] Joined letters, as some fonts have for `=>` and `!=`. Off unless asked for: not everybody likes them.
- [ ] Moving a tab with the mouse.
- [ ] A word from the desktop when a long command is done and the window isn't in front.
- [ ] The bell.
- [ ] Keys of one's own in the settings.
- [ ] Pictures in the terminal.
- [ ] Jumping from prompt to prompt, and choosing all a command printed.
- [ ] Splitting a window. Nobody has asked for it yet.
- [ ] A settings page, for those who don't want to write them in a file.

## Speed

Measured on 27 December 2026.

- [ ] Every letter in colours of its own (a picture made of letters): foot is still faster there. The time
      goes into the library's list of styles, so this is something to offer to Ghostty's makers.
- [ ] A letter that is drawn for the first time takes about 15 µs: a screen full of Chinese never seen before
      20 ms, once.
