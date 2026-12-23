# 2026-12-23: finish one milestone before the next (off by default)

Builders took ready work in milestone order, but a free lane went on to a later milestone while the first was unfinished.
With `FACTORY_ONE_MILESTONE=1` in `config.sh` every lane takes new work only from the current milestone; it moves on when
that milestone has only parked, `needs-human`, undesigned or blocked work left. ETAs still count every milestone.
