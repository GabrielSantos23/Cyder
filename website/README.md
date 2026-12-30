# Waveform website

The landing page for [Waveform](https://github.com/GabrielSantos23/Waveform) (formerly Cyder), the free Windows player for Spotify, YouTube Music, SoundCloud, Bandcamp and local files.

Next.js 16 (App Router), React 19, Tailwind CSS 4.

```sh
npm install
npm run dev      # http://localhost:3000
npm run check    # lint + typecheck + production build
```

- `src/app/page.tsx`: the page and its content
- `src/components/sites/waveform/`: the heat map drawn on canvas, the source picker, brand icons, live GitHub release data
- `src/app/opengraph-image.tsx`: the share image, rendered at build time
- `public/waveform/`: app screenshots and icons

Download links point at the latest release's `cyder.exe` (the file keeps its old name); the version and file sizes are read from the GitHub API in the browser.

## Credits

- Started from [ai-website-cloner-template](https://github.com/JCodesMore/ai-website-cloner-template) (MIT, © 2025 JCodesMore).
- Fonts: Onest and Inter, under the SIL Open Font License.
- Brand icons: [Simple Icons](https://simpleicons.org) (CC0).
