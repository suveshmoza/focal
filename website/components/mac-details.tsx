import { TimerIcon, CaretDownIcon } from '@phosphor-icons/react/ssr';
import Image from 'next/image';

import { MenuPath } from './menu-path';

import styles from './mac-details.module.css';

const chapters = [
  {
    name: 'Your library',
    description:
      'Open one file from Finder or add a folder and its subfolders. Unplug a drive and you can still see previews while they’re cached.',
    items: [
      {
        title: 'Finder tags and metadata',
        body: 'Combine a Finder tag with camera, lens, ISO, dimensions, and capture dates. Filter for favorites, edits, orientation, or format.',
      },
      {
        title: 'Dates and albums',
        body: 'Jump to a year or month. Make an album from multiple folders, then sort your library by date, filename, or size.',
      },
      {
        title: 'Offline storage and privacy',
        body: (
          <>
            Your library index, edits, and previews stay on your Mac. When
            thumbnails take up more than 256 MiB, Focal clears the oldest ones.
            See usage or clear thumbnails in{' '}
            <MenuPath steps={['Settings', 'Library']} />.
          </>
        ),
      },
    ],
  },
  {
    name: 'Viewing and editing',
    description:
      'Pinch to inspect detail, choose a background, or press Tab to hide every control. Run a full-screen slideshow with timing, shuffle, and repeat.',
    items: [
      {
        title: 'Independent windows',
        body: 'Keep a reference open beside an edit. Each window has its own search, selection, and zoom. Reopen recent photos from the menu bar.',
      },
      {
        title: 'Reversible edits',
        body: 'Use the RGB histogram as you adjust light and color. Recover highlights, lift shadows, and fine-tune tint. Revert to the original anytime.',
      },
      {
        title: 'Precise framing',
        body: 'Crop to a preset or draw a freeform frame. Rotate, flip, and straighten to the nearest 0.1°. Focal trims empty corners as you go.',
      },
    ],
  },
  {
    name: 'Export and sharing',
    description:
      'Choose quality, size, and metadata for a batch export. Focal numbers duplicate names. Cancel anytime and keep completed copies.',
    items: [
      {
        title: 'Open With and drag out',
        body: 'Send an original or a full-resolution edited PNG to another app. Drag a selection directly into Finder or copy one edited image to the clipboard.',
      },
      {
        title: 'Sharing and printing',
        body: 'Use the Mac share menu or preview your edited photo on a printed page. For a copy without location or camera details, turn off both options in Export.',
      },
      {
        title: 'Rename, move, and undo',
        body: 'Rename files without losing edits. Reveal originals in Finder or move a batch to Trash. Undo in the same window to bring them back.',
      },
    ],
  },
];

function Artwork({ index }: { index: number }) {
  return (
    <div
      aria-hidden
      className={styles.art}
    >
      {index === 0 && (
        <div className={styles.folder}>
          {['poppies', 'aegean', 'alps'].map((f) => (
            <Image
              key={f}
              alt=''
              src={`/photos/${f}.webp`}
              width={160}
              height={115}
            />
          ))}
          <span>
            <i className='mark' />
          </span>
        </div>
      )}
      {index === 1 && (
        <div className={styles.crop}>
          <Image
            src='/photos/puffin.webp'
            width={220}
            height={144}
            alt=''
          />
          <span />
        </div>
      )}
      {index === 2 && (
        <div className={styles.post}>
          <Image
            src='/photos/coast.webp'
            alt=''
            width={200}
            height={130}
          />
          <span>
            <Image
              src='/photos/lake.webp'
              alt=''
              width={42}
              height={52}
            />
          </span>
        </div>
      )}
    </div>
  );
}

export function MacDetails() {
  return (
    <section
      className={`page-width ${styles.more}`}
      aria-labelledby='tools-title'
    >
      <h2
        className={`section-heading ${styles.heading}`}
        id='tools-title'
      >
        Made for your Mac.
      </h2>
      <div className={styles.tools}>
        {chapters.map(({ name, description, items }, i) => (
          <article key={name}>
            <Artwork index={i} />
            <h3>{name}</h3>
            <p>{description}</p>
            <div>
              {items.map(({ title, body }) => (
                <details key={title}>
                  <summary>
                    {title}
                    <CaretDownIcon
                      size={16}
                      aria-hidden
                    />
                  </summary>
                  <p>{body}</p>
                </details>
              ))}
            </div>
          </article>
        ))}
      </div>
      <div className={styles.measure}>
        <TimerIcon
          size={25}
          aria-hidden
        />
        <details>
          <summary>How did Focal handle 100,000 photos?</summary>
          <p>
            On a MacBook Air with an M4 chip and 24 GB of memory, Focal indexed
            100,000 JPEG paths in 5.57 seconds. The first thumbnail appeared in
            a new window in 68 milliseconds.
          </p>
          <p>
            These are medians from three optimized runs on macOS 27.3. Indexing
            used hard-linked JPEGs in 100 folders. The window test used a
            prebuilt index with sample PNGs. Your first scan will depend on the
            files and drive.
          </p>
        </details>
      </div>
    </section>
  );
}
