# Canonical nira mark

The authoritative logo is `nirang-mark.svg`: the teal network N (#13D8D1) inside the navy rounded square (#081A3A), exactly as shown in the niraNG repository README. This choice was explicitly confirmed by the owner on 2026-11-02.

Keep `nirang-mark.png`, Windows `app_icon.ico`, and the synchronous `BrandMark` loading/UI painter visually identical to that SVG. Transparent outer corners are allowed; removing the navy square or selecting the neon `nirang-logo-concept.png` changes the mark and must not be done as a routine cleanup or quality adjustment. The concept image is not the canonical logo.

Startup must paint this mark on its first Flutter loading frame without waiting for PNG decoding. No separate logo variation for loading, navigation or installation.
