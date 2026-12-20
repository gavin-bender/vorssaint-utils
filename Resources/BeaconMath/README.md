# Beacon chat Markdown and math renderer

`katex.min.js`, `katex.min.css`, and the WOFF2 fonts are unmodified distribution files
from [KaTeX 0.19.1](https://github.com/KaTeX/KaTeX/tree/v0.19.1), MIT licensed. See
`KaTeX-LICENSE`. Only WOFF2 fonts are bundled because Beacon's supported versions
of WebKit can read them. The renderer runs locally and does not load CDN resources.

The files come from the pinned [`katex@0.19.1` npm tarball](https://registry.npmjs.org/katex/-/katex-0.19.1.tgz).
Its published integrity is `sha512-jG8uKntjSEcm2EpQOh0XturpPuuC9r3Sq5HLHdsFdWZT27E672SF19QEi+of0/YeOy15lDgRhKvr5614uRrEfA==`.

`markdown-it.umd.min.js` is the unmodified browser bundle from [markdown-it 15.1.1](https://github.com/markdown-it/markdown-it/tree/15.1.1), MIT licensed. See `Markdown-it-LICENSE`.
The [npm tarball](https://registry.npmjs.org/markdown-it/-/markdown-it-15.1.1.tgz) has published integrity `sha512-WFl3qzM6UE+l16RsKrMG36JkOZKNiKWqnhDvw5ImDyMyqsxYET5IZa8sl1q2I3kal99j+9MKi8xmvIaQ4DG2xg==`.
