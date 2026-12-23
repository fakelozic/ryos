# scout-engine

Written in Blood 0.0.19, the first release. That is an early version, and later ones may not
build this as it is.

    blood check                                  # the types
    blood test                                   # the tests
    blood build scout.main --release --opt s -o scout-engine

Blood links with a program called `ld.lld`. Where there is none, a small script of that name on the
path that runs `zig ld.lld "$@"` does.

    scout-engine refresh HOME NAMES    brings the list of names below HOME up to date
    scout-engine serve NAMES PICKS     answers questions on its input until that is closed

- `refresh.blood` brings the list up to date. It reads only the folders that changed, several at a time.
- `disk.blood` holds the system calls for that.
- `names.blood` is how the list lies in its file, and checks one before it is used.
- `search.blood` and `match.blood` look through it, and say how well a name fits.
- `apps.blood` reads the apps' .desktop files, `picks.blood` keeps what was opened.
- `serve.blood` talks with the card; what they say is written down at its top.
