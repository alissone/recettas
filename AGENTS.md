# Agent notes

## Where the projects live

Paths on the Windows PC, as configured in devdash (the terminal dashboard at
`C:/dev/terminal`). If one has moved, check the `*_ROOT` lines in
`C:/dev/terminal/.env`. That file also holds passwords: search for those lines
only, don't read or print the whole file.

| Project | Path | devdash variable |
| --- | --- | --- |
| recettas (this repo) | `C:/Users/Alisson/Documents/Projetos/recettas` | `RECETTAS_ROOT` |
| mvc_app | `D:/Projetos/mvc_app` | `MVC_ROOT` |
| Tether | `D:/Projetos/Tether` | `TETHER_ROOT` |
| inkpad | `C:/Users/Alisson/Documents/Projetos/inkpad` | `INKPAD_ROOT` |
| Scripts and tools | `C:/dev` | `DEV_ROOT` |

devdash's projects and actions are defined in `C:/dev/terminal/projects.json`.

When a question names another project, look in its folder and read its own
`AGENTS.md` / `CLAUDE.md` before answering.
