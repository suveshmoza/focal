import { GoogleAnalytics } from '@next/third-parties/google';
import type { Metadata } from 'next';
import { ThemeProvider } from 'next-themes';
import localFont from 'next/font/local';

import './globals.css';

const sans = localFont({
  src: '../node_modules/@fontsource-variable/instrument-sans/files/instrument-sans-latin-wght-normal.woff2',
  weight: '400 700',
  variable: '--instrument-sans',
  display: 'swap',
});
const serif = localFont({
  src: '../node_modules/@fontsource/instrument-serif/files/instrument-serif-latin-400-normal.woff2',
  weight: '400',
  variable: '--instrument-serif',
  display: 'swap',
  adjustFontFallback: 'Times New Roman',
});

const title = 'Focal | Photo viewer and editor for Mac';
const description =
  'A native Mac photo viewer and editor for your folders. Search by camera or lens, play Live Photos, edit RAW images, and export photos in batches.';
const siteUrl = process.env.FOCAL_SITE_URL;
const socialImageAlt =
  'Focal. Feature-rich photo viewer and editor for Mac. The top half of the All Photos window shows albums, folders, and a grid of photos.';

export const metadata: Metadata = {
  metadataBase: siteUrl ? new URL(siteUrl) : undefined,
  title,
  description,
  openGraph: {
    type: 'website',
    siteName: 'Focal',
    url: siteUrl,
    title,
    description,
    images: [
      {
        url: '/social/focal-mac.jpg',
        width: 1200,
        height: 630,
        type: 'image/jpeg',
        alt: socialImageAlt,
      },
      {
        url: '/social/focal-mac-square.jpg',
        width: 1080,
        height: 1080,
        type: 'image/jpeg',
        alt: socialImageAlt,
      },
    ],
  },
  twitter: {
    card: 'summary_large_image',
    title,
    description,
    images: [
      {
        url: '/social/focal-mac-x.jpg',
        width: 1200,
        height: 600,
        type: 'image/jpeg',
        alt: socialImageAlt,
      },
    ],
  },
};

export default function RootLayout({ children }: LayoutProps<'/'>) {
  return (
    <html
      lang='en'
      className={`${sans.variable} ${serif.variable}`}
      suppressHydrationWarning
    >
      <body className='font-sans antialiased'>
        <ThemeProvider
          attribute='class'
          disableTransitionOnChange
        >
          {children}
        </ThemeProvider>
      </body>
      {process.env.NODE_ENV === 'production' && (
        <GoogleAnalytics gaId='G-SH3G36YET8' />
      )}
    </html>
  );
}
