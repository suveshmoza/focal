import {
  ArrowUpIcon,
  GithubLogoIcon,
  PlusIcon,
} from '@phosphor-icons/react/ssr';
import Image from 'next/image';

import { AdjustDemo } from '@/components/adjust-demo';
import { Download } from '@/components/download';
import { TourChapters, TourButton } from '@/components/features';
import { Filmstrip } from '@/components/filmstrip';
import { FirstLaunch } from '@/components/first-launch';
import { Formats } from '@/components/formats';
import {
  HeaderActions,
  ThemeToggle,
  WhatsNew,
  Shortcuts,
} from '@/components/header-actions';
import { LibraryDemo } from '@/components/library-demo';
import { MacDetails } from '@/components/mac-details';
import { MenuPath } from '@/components/menu-path';
import { StudioProvider } from '@/components/studio';

const questions = [
  {
    q: 'Which Macs can run Focal?',
    a: 'Focal runs on Apple silicon and Intel Macs with macOS 14 Sonoma or later.',
  },
  {
    q: 'What if macOS can’t verify Focal when I first open it?',
    a: <FirstLaunch />,
  },
  {
    q: 'How do I update Focal?',
    a: 'Quit Focal and replace the app in Applications. Keep your library and preferences in place. If macOS asks you to renew folder access, choose the same folder again.',
  },
  {
    q: 'Can I open a folder just once?',
    a: (
      <>
        Yes. Open one photo from Finder with{' '}
        <MenuPath steps={['Open With', 'Focal']} />. Choose Browse This Folder…
        if prompted, then use the arrow keys to explore its neighbors. You can
        also drop a selection of files onto Focal without adding their folders
        to the library.
      </>
    ),
  },
  {
    q: 'Do my photos stay private?',
    a: 'Focal works offline. It stores the library index, previews, and edits on your Mac. Your photos stay in the folders you choose. For copies without camera or GPS details, turn those options off in Export. Photos you share directly can still include this information.',
  },
  {
    q: 'Which photos and videos can I open?',
    guide: true,
    a: 'Focal opens JPEG, HEIC, HEIF (including HIF), PNG, TIFF, WebP, GIF, AVIF, JPEG XL, JPEG 2000, BMP, and camera RAW files supported by your Mac. You can also play MOV, MP4, and M4V files with compatible codecs.',
  },
  {
    q: 'Can I edit videos or animations?',
    a: 'Videos play in the viewer. Editing, printing, and export are for photos. To work on an animated GIF or WebP, pause on the frame you want and choose Edit Current Frame… to save a separate PNG.',
  },
  {
    q: 'Can I customize the library and viewer?',
    a: 'Choose thumbnail size, filenames, filmstrip visibility, and viewer background in Settings. Sort by date taken, date modified, filename, or size. Combine filters for favorites, edit status, format, orientation, and Finder tags.',
  },
  {
    q: 'How does Focal recognize Live Photos?',
    a: 'Keep the JPEG, HEIC, or HEIF photo beside its matching MOV. Open both files together or give Focal access to the folder. Focal matches their embedded identifiers. Edits, sharing, export, and Move to Trash apply to the still. Open the MOV separately to work with the video.',
  },
  {
    q: 'What happens when a drive is disconnected?',
    a: (
      <>
        Cached previews stay available until the cache needs space. Reconnect
        the drive to work with originals. Focal automatically clears older
        thumbnails, and you can check disk usage or clear the cache in{' '}
        <MenuPath steps={['Settings', 'Library']} /> without losing edits.
      </>
    ),
  },
  {
    q: 'Will editing change the original file?',
    a: 'Focal saves adjustments separately, so you can revisit or undo them. Removing a folder or deleting an album leaves the files on disk. Use Open With to send the original or an edited PNG to another app. Rename and Move to Trash act on the originals. You can undo a move to Trash in the same window.',
  },
  {
    q: 'Can I export several photos at once?',
    a: 'Select photos and press ⇧⌘E. Choose JPEG, HEIC, PNG, TIFF, or lossless WebP. Keep the original size or limit the long edge. Keep browsing while Focal exports and numbers duplicate names. If you cancel, completed copies stay in the destination folder.',
  },
];

function Brand() {
  return (
    <a
      href='#home'
      aria-label='Focal home'
      className='brand'
    >
      <span
        className='mark'
        aria-hidden
      />
      Focal
    </a>
  );
}

const directoryBadges = [
  {
    href: 'https://macapp.directory/apps/focal?ref=badge',
    src: 'https://macapp.directory/badge/listed-light.svg',
    alt: 'Listed on macapp.directory',
    width: 208,
    height: 54,
  },
  {
    href: 'https://maczone.app/apps/focal?ref=badge',
    src: 'https://maczone.app/badge.svg?theme=light',
    alt: 'Featured on MacZone',
    width: 200,
    height: 54,
  },
  {
    href: 'https://www.trymacapps.com',
    src: 'https://www.trymacapps.com/badge.png',
    alt: 'Featured on TryMacApps',
    width: 200,
    height: 67,
  },
];

export default function Home() {
  const download = process.env.FOCAL_DOWNLOAD_URL;
  return (
    <StudioProvider>
      <a
        href='#main'
        className='skip sr-only focus:not-sr-only'
      >
        Skip to content
      </a>
      <Filmstrip>
        <header className='cover-width'>
          <Brand />
          <HeaderActions />
        </header>
        <div
          className='cover-width intro'
          id='main'
        >
          <h1>
            Your photos,
            <br />
            right at home.
          </h1>
          <p>
            View and edit photos right in your Mac folders. Open RAW files, Live
            Photos, play GIF and videos.
          </p>
          <div className='actions'>
            {download && <Download url={download} />}
            <TourButton />
          </div>
          <span className='system-line'>
            macOS 14 or later <span aria-hidden>·</span>
            <a
              href='https://github.com/suveshmoza/focal'
              className='inline-flex items-center gap-1.5 font-medium underline-offset-4 hover:underline'
            >
              <GithubLogoIcon
                size={16}
                weight='fill'
                aria-hidden
              />
              Open source on GitHub
            </a>
          </span>
          <a
            href='https://www.producthunt.com/products/focal-6?embed=true&amp;utm_source=badge-featured&amp;utm_medium=badge&amp;utm_campaign=badge-focal-7'
            target='_blank'
            rel='noopener noreferrer'
            className='mt-5 w-[180px] max-w-full'
          >
            <Image
              alt='Focal - Browse and edit photos on Mac without importing them | Product Hunt'
              width={250}
              height={54}
              src='https://api.producthunt.com/widgets/embed-image/v1/featured.svg?post_id=1376519&amp;theme=neutral&amp;t=1797941026128'
              unoptimized
            />
          </a>
        </div>
      </Filmstrip>
      <main>
        <Formats />
        <section
          id='features'
          className='library'
          aria-labelledby='features-title'
        >
          <div className='page-width'>
            <div className='section-intro'>
              <h2
                id='features-title'
                className='section-heading'
              >
                Find the shot.
              </h2>
              <p>
                Explore a sample library of 29 photos. Open an album, search by
                filename, or filter by lens, ISO, and date.
              </p>
            </div>
            <LibraryDemo />
            <TourChapters />
          </div>
        </section>
        <section
          id='edit'
          className='editing'
          aria-labelledby='edit-title'
        >
          <div className='page-width'>
            <div className='section-intro'>
              <h2
                className='section-heading'
                id='edit-title'
              >
                Get the light just right.
              </h2>
              <p>
                Pick a cover photo and try four adjustments in your browser.
                Compare with the original, then save your version as a JPEG.
              </p>
            </div>
            <AdjustDemo />
            <p className='edit-caption'>
              Focal for Mac also adjusts highlights, shadows, and tint. Crop and
              straighten photos, then{' '}
              <a href='#formats'>export in five formats</a>.
            </p>
          </div>
        </section>
        <MacDetails />
        <section
          id='faq'
          className='page-width faq'
          aria-labelledby='faq-title'
        >
          <div>
            <h2
              id='faq-title'
              className='section-heading'
            >
              Questions
            </h2>
            <div className='resources'>
              <Shortcuts />
              <WhatsNew />
            </div>
          </div>
          <div>
            {questions.map(({ q, a, guide }) => (
              <details key={q}>
                <summary>
                  {q}
                  <PlusIcon
                    size={20}
                    aria-hidden
                    className='shrink-0'
                  />
                </summary>
                <p>
                  {a}
                  {guide && (
                    <>
                      {' '}
                      <a
                        className='text-accent underline underline-offset-4'
                        href='#formats'
                      >
                        Check a file extension
                      </a>
                    </>
                  )}
                </p>
              </details>
            ))}
          </div>
        </section>
        <section
          className='closing'
          aria-labelledby='closing-title'
        >
          <Image
            src='/photos/alps.webp'
            alt=''
            fill
            sizes='100vw'
          />
          <div className='relative'>
            <Image
              src='/mac-icon.png'
              alt=''
              width={104}
              height={104}
              className='mac-icon'
            />
            <h2
              className='section-heading'
              id='closing-title'
            >
              Focal for Mac
            </h2>
            <p>macOS 14 or later on Apple silicon and Intel</p>
            {download && (
              <div className='actions'>
                <Download url={download} />
              </div>
            )}
            <div className='directory-badges'>
              {directoryBadges.map(({ href, ...image }) => (
                <a
                  key={href}
                  href={href}
                  target='_blank'
                  rel='noopener noreferrer'
                >
                  <Image
                    {...image}
                    unoptimized
                  />
                </a>
              ))}
            </div>
          </div>
        </section>
      </main>
      <footer className='page-width'>
        <Brand />
        <nav aria-label='Footer'>
          <a href='#formats'>Formats</a>
          <a href='#features'>Features</a>
          <a href='#edit'>Editor</a>
          <a href='#faq'>FAQ</a>
        </nav>
        <div className='flex items-center gap-5'>
          <ThemeToggle />
          <a
            href='#home'
            className='inline-flex items-center gap-2 text-[15px] font-medium'
          >
            Back to top <ArrowUpIcon size={17} />
          </a>
        </div>
      </footer>
    </StudioProvider>
  );
}
