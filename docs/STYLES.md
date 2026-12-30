# Styles

How the control room looks (`scripts/app/`, D132): an instrument on paper. Warm paper and ink, one accent, and four
colours that mean a state and nothing else. The rules behind it: [design guidelines](policy/design-guidelines.md).

The values live in `TOKENS` in [`scripts/app/kit.py`](../scripts/app/kit.py), and the pairs that must keep their
contrast in `PAIRS` beside it. Change a value there and here together: `./test.sh control-room` computes every pair
and compares both tables with the code.

## Colours

| Token | Light | Dark | Use |
|---|---|---|---|
| `--bg` | `#FAF7F0` | `#1C1917` | the page |
| `--panel` | `#FFFDF8` | `#262220` | tiles, tables and cards: slightly lifted |
| `--ink` | `#2B2724` | `#EDE8E0` | text |
| `--muted` | `#625A52` | `#ABA399` | secondary text, labels |
| `--line` | `#D9D0C1` | `#403A34` | hairlines; decoration only, never the one carrier of meaning |
| `--rule` | `#8C8273` | `#857B6F` | a border that means something: inputs, a tile on hover |
| `--accent` | `#1F3A5F` | `#A9C1E6` | links, focus outline |
| `--on-accent` | `#FAF7F0` | `#1C1917` | text on the accent |
| `--band` | `#2B2724` | `#0F0D0C` | the nav band |
| `--on-band` | `#FAF7F0` | `#EDE8E0` | text on the band, the current tab's underline |
| `--on-band-dim` | `#CFC9C0` | `#BDB6AD` | a tab in the nav that is not the current one |
| `--ok` | `#1A6E3C` | `#5CC98A` | state: fine, running |
| `--bad` | `#B3261E` | `#FF8A80` | state: failed |
| `--warn` | `#855000` | `#F0A23A` | state: needs a look, known issue |
| `--busy` | `#1D55AD` | `#8AB4FF` | state: at work now |
| `--ok-bg` | `#E2F0E4` | `#1A3325` | ground of an ok chip |
| `--bad-bg` | `#F9E2DE` | `#40201D` | ground of a failed chip |
| `--warn-bg` | `#F7EBD3` | `#3A2A12` | ground of a warning chip |
| `--busy-bg` | `#E1E9F6` | `#1C2B45` | ground of a busy chip |
| `--off-bg` | `#EDE8DE` | `#302B27` | ground of a neutral chip |

- Green, red, amber and blue are for state only: never a heading, a link or decoration.
- The accent is navy, not the terracotta of the edition kit: terracotta sits too close to the red and amber of a state.
- Dark mode is its own set of values, not the light one inverted.

## Contrast

Least ratio: 4.5 for text, 7 for body text, 3 for a border or mark that carries meaning (WCAG 2.2 AA).

| Text | On | Light | Dark | Needs |
|---|---|---|---|---|
| `--ink` | `--bg` | 13.84 | 14.34 | 7 |
| `--ink` | `--panel` | 14.56 | 12.93 | 7 |
| `--muted` | `--bg` | 6.32 | 7.02 | 4.5 |
| `--muted` | `--panel` | 6.66 | 6.33 | 4.5 |
| `--muted` | `--off-bg` | 5.54 | 5.62 | 4.5 |
| `--accent` | `--bg` | 10.73 | 9.54 | 4.5 |
| `--accent` | `--panel` | 11.30 | 8.60 | 4.5 |
| `--on-accent` | `--accent` | 10.73 | 9.54 | 4.5 |
| `--on-band` | `--band` | 13.84 | 15.90 | 7 |
| `--on-band-dim` | `--band` | 9.00 | 9.66 | 7 |
| `--ok` | `--bg` | 5.88 | 8.47 | 4.5 |
| `--ok` | `--panel` | 6.19 | 7.64 | 4.5 |
| `--ok` | `--ok-bg` | 5.34 | 6.59 | 4.5 |
| `--bad` | `--bg` | 6.11 | 7.66 | 4.5 |
| `--bad` | `--panel` | 6.43 | 6.91 | 4.5 |
| `--bad` | `--bad-bg` | 5.28 | 6.38 | 4.5 |
| `--warn` | `--bg` | 6.24 | 8.27 | 4.5 |
| `--warn` | `--panel` | 6.57 | 7.46 | 4.5 |
| `--warn` | `--warn-bg` | 5.65 | 6.54 | 4.5 |
| `--busy` | `--bg` | 6.64 | 8.37 | 4.5 |
| `--busy` | `--panel` | 6.99 | 7.55 | 4.5 |
| `--busy` | `--busy-bg` | 5.82 | 6.79 | 4.5 |
| `--rule` | `--bg` | 3.53 | 4.21 | 3 |
| `--rule` | `--panel` | 3.72 | 3.80 | 3 |

`--line` on `--bg` is about 1.4:1 on purpose: a hairline is decoration.

## Type

- System sans (`kit.FONT`) for everything: these pages are figures and names, not prose. No web fonts (the CSP allows none).
- Three sizes: 16 px body, 13 px secondary text, 24 px for a figure that matters and for the page title. Nothing under 12 px.
- One label recipe, `.lbl`: 12 px, weight 600, capitals, tracked 0.09em, in `--muted`. Tile headings, section headings, the nav.
- Figures are tabular (`.num`), so columns line up. A zero is regular weight and muted, so the eye lands on what is not zero.
- Weight 400 or heavier everywhere.

## State

- A state is a chip (`kit.chip`): a drawn symbol and a word on a tinted ground. `✓` ok, `✗` failed, `⚠` needs a look,
  `…` at work, `–` neutral. Never colour alone, and never an emoji, which looks different on every system.
- Emoji mark a tab, one each, in the nav and on Home's tiles: 🏠 🤖 🕒 🧠 🧰 📊 🔀 🧩. Nowhere else.

## Shape

- Hairlines and space carry the structure. A box is for something that can be tapped.
- Corners are square or nearly so (2 to 4 px). No shadows, no gradients.
- A tile has a 3 px ink rule on top; on hover it turns to the accent.
- Tap targets are at least 44 px tall.

## One layer for every tab

`kit.LOOK_CSS` is added by `kit.shell()` after a tab's own stylesheet (D133): 16 px text, the title size, section
headings in the label recipe, the corners, the chip shape. It wins by order, so a tab rule on the same selector loses
without a warning: to differ on purpose, use a more specific selector and say why in a comment.

The Audit charts and the Memory chart keep their own series colours; they are not in `PAIRS`.
