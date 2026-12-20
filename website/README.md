# Focal website

The landing page runs independently of the Mac app. Use Node.js 24 or later and the pnpm version in `package.json`. From the website directory, run

```sh
pnpm install --frozen-lockfile
pnpm dev
```

Open [localhost:3000](http://localhost:3000). Run `pnpm build` followed by `pnpm start` to preview the production build.

## Checks

- `pnpm lint` runs Oxlint and checks formatting with Oxfmt.
- `pnpm exec next typegen && pnpm exec tsc --noEmit` checks TypeScript.
- `pnpm fmt` formats files and sorts imports.
- Test the filmstrip with the arrow keys, a swipe, and F for favorites. Expand a photo to start a slideshow. Open the tour and verify that navigation changes the screenshot and description together.
- Open Formats and check `DSC_0421.NEF`, `.heif`, `JPEG XL`, `clip.mov`, and an unknown extension. Drop a file and confirm that only its name appears in the search field. Escape clears the results.
- Open the sample library and filter for 35 mm, ISO up to 400, and dates from January 2025. Expect 11 results. Try an empty search result and clear all filters.
- Edit a cover photo, compare with the original by holding the button or M, and save a JPEG. Verify that favorites and adjustments appear across the page. Reset the photo. Check both color schemes, reduced motion, keyboard navigation, and a narrow viewport.

## Downloads

With no `FOCAL_DOWNLOAD_URL` the site offers the tour. Set the build variable to the direct HTTPS URL of a preview ZIP or DMG to show **Download for Mac**. The dialog uses the URL extension for installation instructions and assumes a locally signed, unnotarized preview. Review this text if the signing method changes. Rebuild after changing the URL.

For production, set this once and redeploy. GitHub serves `Focal-macOS.dmg` from the latest stable release. Upload the same filename with each release to keep the link working.

```dotenv
FOCAL_DOWNLOAD_URL=https://github.com/suveshmoza/focal/releases/latest/download/Focal-macOS.dmg
```

For a local ZIP, copy the packaged preview to `public/Focal.zip` and set `FOCAL_DOWNLOAD_URL=/Focal.zip` in `.env.local`. Both are ignored by Git. Anything in `public/` is served even if the download button is hidden. Keep local packages out of the deployment directory.

## Content and assets

- `components/photos.ts` lists the seven generated cover photographs in `public/photos/`. `components/studio.tsx` shares favorites and adjustments across the filmstrip, library, and editor. Reloading the page resets the demo.
- `components/formats.tsx` lists the Mac app’s input, playback, and export formats. Check changes against `LibraryQuery.swift`, `VideoFile.swift`, and `ImagePipeline.swift` in Focal. RAW suffixes are examples. Installed macOS readers determine camera support. File lookup uses only the filename in memory.
- `components/library-data.ts` defines the sample library and fictional camera data. The small WebP files in `public/library/` are previews. Only the seven cover photos have full-size versions for editing.
- `components/features.tsx` supplies the tour and chapter buttons. The 2400 × 1540 WebP images in `public/captures/` show native Focal views rendered offscreen with a fictional sample library. The metadata sheet is composited over the library grid.
- `components/adjust-demo.tsx` approximates four controls with a color matrix, sampled RGB histogram, and browser-side JPEG export. The Mac app uses its own image pipeline.
- `components/header-actions.tsx` holds shortcuts and release highlights. `components/mac-details.tsx` describes the native features and benchmark conditions. The FAQ lives in `app/page.tsx`.
- Instrument Sans and Instrument Serif are bundled locally from Fontsource.

## Social previews

Set `FOCAL_SITE_URL` to the public origin, including `https://`, before building for deployment. The image URLs, dimensions, and alt text are in [app/layout.tsx](app/layout.tsx).

| Preview                     | Image                                               | Size        |
| --------------------------- | --------------------------------------------------- | ----------- |
| Open Graph                  | [Focal for Mac](public/social/focal-mac.jpg)        | 1200 × 630  |
| Open Graph and square posts | [Focal for Mac](public/social/focal-mac-square.jpg) | 1080 × 1080 |
| X large card                | [Focal for Mac](public/social/focal-mac-x.jpg)      | 1200 × 600  |

The earlier cabin and photo print designs remain in [public/social/](public/social/). The original Faroe Islands preview still resolves at `/opengraph-image.png`.
