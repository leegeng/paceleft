# Website

The source of https://paceleft.tynamics.com: plain HTML and CSS, English at `/` and Korean at `/ko/`.

- `content/<language>/`: the text of each page. The first lines are its title and description.
- `build.py`: adds the header, footer and search tags, and writes `public/`. The privacy pages come from `PRIVACY.md` and `docs/ko/privacy.md`, so edit those instead.
- `public/`: what is served. Commit it after building.

```bash
python3 web/build.py
```

It needs only Python 3, and it stops if a page is missing in one language or a link leads nowhere. No analytics, cookies or outside scripts.
