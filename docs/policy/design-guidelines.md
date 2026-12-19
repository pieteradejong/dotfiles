# Website and app design guidelines

What every website and app here looks like and reads like, whatever the stack. Layout on phones has its own checks:
the `mobile-vetting` skill ([checklist](../../claude/skills/mobile-vetting/references/checklist.md)).

A project's own colours and type go in its `docs/STYLES.md`: each colour's hex value, where it may be used, and the
contrast of every text and background pair.

## Text legibility

**If someone has to lean in to read it, it is broken.** Check it whenever a colour, font, background or photo changes,
small colour tweaks included.

1. **Contrast.** Text is at least 4.5:1 against its background. Large text (24 px, or 18.66 px bold) is at least 3:1.
   Icons, input borders and focus outlines that carry meaning are at least 3:1 (WCAG 2.2 AA, 1.4.3 and 1.4.11). Aim for
   7:1 in long body text.
2. **Both directions.** A brand colour that reads well on black can fail on white, and the other way round. For each
   brand colour, write down which text colour goes on it. Orange, yellow and light green take black text, not white.
3. **Every state.** Check hover, focus, visited, error, placeholder, open menus and dialogs, and dark mode as well
   as the page at rest. Disabled controls are exempt from the ratio, but should still be readable.
4. **Text over a photo or video** gets a solid panel or a gradient behind it. Measure against the lightest part of the
   picture that the text can land on, at each screen size, because the crop changes.
5. **Size.** Body text and form fields are 16 px or more. Labels and legal text are 13 px or more. Nothing is under 12 px.
6. **Weight.** Coloured text, and text on a coloured background, is regular (400) or heavier. Light weights (300 and
   under) are for large text only. A contrast ratio does not see thin strokes, so look at a screenshot too.
7. **Spacing.** Body line height is about 1.5, and lines run to about 75 characters. Text can be zoomed to 200%
   without being cut off.
8. **Colour is never the only signal.** Links in running text are underlined; errors and states also have words or a symbol.

### How to check

- Measure the rendered page rather than judging by eye or only comparing hex values. Transparency, gradients and photos
  change the real background. Take the text's colour and compare it with the pixels behind it, in a browser.
- Put the check in the project's `./test.sh`, at phone and desktop widths, and break it once on purpose to prove it fails.
- Then look at the screenshots.
