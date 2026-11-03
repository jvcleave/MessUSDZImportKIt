# Specular fixture provenance

`specular.usda` is a locally authored three-triangle scene using constant RGB
specular reflectance, a specular texture with a constant diffuse color, an
authored glossiness texture with nonidentity scale/bias, and an ordinary metallic
material with inactive specular inputs. `specular.usdz` packages that scene as
`scene.usda` and a generated 1-by-1 RGBA PNG named `sample.png` whose pixel is
`[64, 128, 192, 255]`. ZIP members are uncompressed and aligned to 64-byte offsets.

The geometry follows the package's minimal authored triangle fixture. No content
from the reported Angelica model is included. This fixture uses the same license
as the package source.
