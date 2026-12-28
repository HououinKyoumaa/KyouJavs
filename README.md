# KyouCodeJ (KyouJavs)

Aplicación Android en Flutter con backend Dockerizado en FastAPI (Raspberry Pi + Tailscale Funnel) para explorar, organizar y reproducir fichas de `jav.guru`.

## Características principales (v2.0.0)
- **Inicio completo**: Más recientes, `SUBS`, `JAV`, `MR`, `AMATEUR`, `IV`, `4K`, `HOT` (Hoy/Semana/Mes/Histórico), menú interactivo de `TAGS` (Tags, Actrices, Actores, Sellos, Estudios, Series) y `RANDOM` con paginación y pre-carga.
- **Buscador inteligente**: Historial de búsquedas en SQLite, detección automática de códigos copiados en el portapapeles, filtros interactivos desde cualquier ficha y paginación completa.
- **Mi lista en SQLite**: Filtros por estado (`Pendiente`, `Viendo`, `Visto`, `Favorito`), buscador interno, calificación de 1–5 estrellas, notas personales y vista Lista / Cuadrícula (2 columnas).
- **Reproductor nativo avanzado**: Extracción directa de `.m3u8`/`.mp4` con gestos (`±10s`, brillo, volumen), selector de calidad HLS, subtítulos, auto-fallback de servidores, Picture-in-Picture (PiP), envío a Smart TV (DLNA) y progreso guardado (*Continuar viendo*).
- **Privacidad y Actualizaciones OTA**: Bloqueo biométrico/PIN con `FLAG_SECURE` y actualizador integrado conectado a este repositorio (`update.json` + GitHub Releases).
