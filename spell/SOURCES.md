# Spell dictionaries

The four bundled English and German runtime dictionaries and suggestion tables
match the published [Vim runtime spell resources](https://ftp.nluug.nl/pub/vim/runtime/spell/).
Keep each suggestion table with its matching dictionary to preserve offline
spelling and correction suggestions.

| Resource | SHA-256 |
| --- | --- |
| `de.utf-8.spl` | `73c7107ea339856cdbe921deb92a45939c4de6eb9c07261da1b9dd19f683a3d1` |
| `de.utf-8.sug` | `13d0ecf92863d89ef60cd4a8a5eb2a5a13a0e8f9ba8d1c6abe47aba85714a948` |
| `en.utf-8.spl` | `fecabdc949b6a39d32c0899fa2545eab25e63f2ed0a33c4ad1511426384d3070` |
| `en.utf-8.sug` | `5b6e5e6165582d2fd7a1bfa41fbce8242c72476222c55d17c2aa2ba933c932ec` |

Refer to the published [German source notes](https://ftp.nluug.nl/pub/vim/runtime/spell/README_de.txt)
and [English source and license notices](https://ftp.nluug.nl/pub/vim/runtime/spell/README_en.txt)
for upstream attribution and redistribution terms.

`spellings.utf-8.add` is the curated project vocabulary. The editor compiles it
outside the checkout. Interactive word additions go into the active profile’s
state directory.
