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
| `import` | 0.280 | A pebble set down on a tile | `7e08c6745f54788c2ca9e34fdf3a978cb619906f761a2e3f1adc9de2fea9d034` |
| `deriveComplete` | 0.420 | A small cup tapped twice, the second note higher | `d82630f9f4dd2c11234432205fa2cc172cdb6b3205ac103a366b4065c3d47185` |
| `exportComplete` | 0.340 | A ceramic lid settling onto a jar | `f0d74c232756139ed2c76661271b377a1fb209e5b55f73d97798c25bea74365b` |
| `batchComplete` | 1.010 | Three rising clinks, the last one left to ring | `a56b187e0994dba1e485f9655fb79a4552f5ff9c94f3f3d7932e648d8d80dd9d` |
| `variantCreated` | 0.200 | A dry brush flick that ends in a light tap | `6724659a01645c8b9a1975e9a7034ecd70ae23f5c7abebc65c9cbf998ac68544` |
| `error` | 0.540 | Two muted stone taps, the second lower | `c75a66acefd6d7bf5db7bbe64982535a0cd944918e954419f124cdcd9b4cbe52` |
