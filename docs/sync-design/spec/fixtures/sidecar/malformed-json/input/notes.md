---
reader: notes
version: 1
document: Malformed.pdf
fingerprint: sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
---

# Notes · Malformed

## p. 1
<!-- reader {"id":"n_bad", not valid json} -->
> broken json quote

Body attached to broken json comment.

## p. 2
<!-- reader [1, 2, 3] -->
> array instead of object

## p. 3
<!-- reader {"id":"n_good","page":3,"prefix":"","quote":"valid note survives","suffix":""} -->
> valid note survives

Good body.
