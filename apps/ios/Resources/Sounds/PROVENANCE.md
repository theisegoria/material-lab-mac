# Interface sounds: provenance

Every cue is made by `scripts/interface_sounds.py` from arithmetic only: decaying sine waves and filtered noise.
No recording, sample library or machine learning model is involved. The script, its table and these sounds are
dedicated to the public domain under CC0-1.0.

Each file is 48 kHz, mono, 16-bit CAF. To check that the files match the script, run

```sh
python3 scripts/interface_sounds.py --check
```

| Cue | Length (s) | What it is | SHA-256 |
|---|---|---|---|
| `captureSaved` | 0.170 | A small tile set gently into place | `5ddce392f9055e1a0d073f6de3de835c4e5f7fd639b16e59b68818384491f19c` |
| `deriveComplete` | 0.420 | A small cup tapped twice, the second note higher | `d82630f9f4dd2c11234432205fa2cc172cdb6b3205ac103a366b4065c3d47185` |
| `exportComplete` | 0.340 | A ceramic lid settling onto a jar | `f0d74c232756139ed2c76661271b377a1fb209e5b55f73d97798c25bea74365b` |
| `error` | 0.540 | Two muted stone taps, the second lower | `c75a66acefd6d7bf5db7bbe64982535a0cd944918e954419f124cdcd9b4cbe52` |
