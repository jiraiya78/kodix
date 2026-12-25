Copy of media_kit_video 2.0.1 (MIT) without its example folder. Changes, all marked "Kodix":
`PlatformVideoController.fit` and `refit()`, so films are drawn at the size of the screen.
The original always draws at the film's own size, which makes the engine's scalers useless.
When moving to a newer version, carry these over or check whether it offers the same.

Also fixed for Windows: two races while the picture surface changes size, which could end the app
(a texture asked for before it was stored; textures released while being copied).
