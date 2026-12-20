'use client';

import {
  ApertureIcon,
  CaretDownIcon,
  CirclesThreeIcon,
  ExportIcon,
  FileMagnifyingGlassIcon,
  ImagesIcon,
  MagnifyingGlassIcon,
  VideoCameraIcon,
  XCircleIcon,
} from '@phosphor-icons/react/ssr';
import Image from 'next/image';
import { useRef, useState } from 'react';

import { MenuPath } from './menu-path';

import styles from './formats.module.css';

const formatMenu = <MenuPath steps={['View', 'Filter', 'File Format']} />;

const stills = [
  ['JPEG', 'jpg jpeg jpe'],
  ['HEIC', 'heic'],
  ['HEIF', 'heif hif'],
  ['PNG', 'png'],
  ['TIFF', 'tif tiff'],
  ['WebP', 'webp'],
  ['AVIF', 'avif'],
  ['GIF', 'gif'],
  ['JPEG XL', 'jxl'],
  ['JPEG 2000', 'jp2 jpf jpx j2k j2c'],
  ['BMP', 'bmp dib'],
];

// RAW extensions vary with the camera readers on the visitor’s Mac.
const groups = [
  {
    name: 'Open and edit',
    icon: ImagesIcon,
    summary:
      'JPEG, HEIC, HEIF, PNG, TIFF, WebP, AVIF, GIF, JPEG XL, JPEG 2000, and BMP.',
    formats: stills,
    detail:
      'For still images, edits stay separate from your files. You can revert to the original or export a copy in any of the five output formats.',
  },
  {
    name: 'Camera RAW',
    icon: ApertureIcon,
    summary:
      'DNG, CR2, CR3, NEF, ARW, RAF, RW2, and more. Support depends on your camera model and macOS version.',
    formats: [
      [
        'Camera RAW',
        '3fr arw cr2 cr3 crw dcr dng erf fff iiq mos mrw nef nrw orf pef raf raw rw2 rwl sr2 srf srw',
      ],
    ],
    detail:
      'On supported Macs, open and adjust RAW photos, filter by RAW, and export rendered copies. Camera model and macOS version determine compatibility.',
  },
  {
    name: 'Video playback',
    icon: VideoCameraIcon,
    summary: 'MOV, MP4, and M4V with codecs your Mac can play.',
    formats: [
      ['QuickTime MOV', 'mov'],
      ['MP4', 'mp4'],
      ['M4V', 'm4v'],
    ],
    detail:
      'Play, pause, scrub, and change the volume with codecs your Mac supports. Slideshows use a still preview. Video editing, printing, and export aren’t available.',
  },
  {
    name: 'Live Photos and animations',
    icon: CirclesThreeIcon,
    summary:
      'Play Live Photos and animated GIF or WebP files. Save an animation frame as a PNG to edit it.',
    formats: [
      ['Live Photos', 'jpg jpeg jpe heic heif hif mov'],
      ['Animated GIF', 'gif'],
      ['Animated WebP', 'webp'],
    ],
    detail:
      'A Live Photo needs a JPEG, HEIC, or HEIF still and a MOV with matching identifiers in the same folder. Edits and exports affect only the still. For animations, export the current frame or use the first frame in a batch.',
  },
  {
    name: 'Export a copy or a batch',
    icon: ExportIcon,
    summary: 'JPEG, HEIC, PNG, TIFF, and lossless WebP.',
    formats: [
      ['JPEG', 'jpg'],
      ['HEIC', 'heic'],
      ['PNG', 'png'],
      ['TIFF', 'tiff'],
      ['Lossless WebP', 'webp'],
    ],
    detail:
      'Set JPEG or HEIC quality, limit the long edge, and choose whether to include camera details and location. JPEG flattens transparency onto white. WebP allows up to 16,383 pixels per side.',
  },
];

function FileStack() {
  return (
    <div
      className={styles.stack}
      aria-hidden
    >
      {[
        ['poppies', 'HEIC'],
        ['aegean', 'MOV'],
        ['alps', 'RAW'],
      ].map(([file, label]) => (
        <div
          className={styles.paper}
          key={label}
        >
          <Image
            src={`/photos/${file}.webp`}
            width={128}
            height={96}
            alt=''
            draggable={false}
          />
          <span>{label}</span>
        </div>
      ))}
    </div>
  );
}

function matches(query: string) {
  // Normalize both bare file types and filenames. Never read file contents.
  const text = query.trim().toLowerCase();
  const extension = text.includes('.')
    ? text.slice(text.lastIndexOf('.') + 1)
    : '';
  const term = (extension || text).replace(/[\s-]/g, '');
  const exact = stills.find(([, extensions]) =>
    extensions.split(' ').includes(term),
  );
  return groups.flatMap((group) => {
    const all =
      !extension &&
      !exact &&
      group.name.toLowerCase().replaceAll(' ', '').includes(term);
    if (group.name === 'Camera RAW' && !all) {
      const [label, suffixes] = group.formats[0];
      const matched = suffixes
        .split(' ')
        .filter((suffix) =>
          extension ? suffix === term : suffix.startsWith(term),
        );
      return matched.length
        ? [{ ...group, formats: [[label, matched.join(' ')]] }]
        : [];
    }
    const formats = group.formats.filter(
      ([name, suffixes]) =>
        all ||
        (exact && name === exact[0]) ||
        (!extension &&
          !exact &&
          name.toLowerCase().replaceAll(' ', '').includes(term)) ||
        suffixes
          .split(' ')
          .some((suffix) =>
            extension || exact ? suffix === term : suffix.startsWith(term),
          ),
    );
    if (!formats.length) return [];
    if (group.name === 'Live Photos and animations') {
      const pairs = formats.some(([format]) => format === 'Live Photos');
      const animated = formats.some(([format]) =>
        format.startsWith('Animated'),
      );
      if (!animated)
        return [
          {
            ...group,
            formats: [],
            name: 'Part of a Live Photo',
            detail:
              'Play the pair when a JPEG, HEIC, or HEIF still and a MOV have matching identifiers and share a folder. Editing and export apply to the still only.',
          },
        ];
      if (!pairs)
        return [
          {
            ...group,
            formats,
            name: 'Animation playback',
            detail:
              'Pause on a frame to export it or open a separate PNG in the editor. Batch export uses the first frame. Dragging or sharing keeps the original animation.',
          },
        ];
    }
    return [{ ...group, formats }];
  });
}

export function Formats() {
  const [query, setQuery] = useState('');
  const [dragging, setDragging] = useState(false);
  const input = useRef<HTMLInputElement>(null);
  const active = Boolean(query.trim());
  const results = active ? matches(query) : groups;
  function clear() {
    setQuery('');
    input.current?.focus({ preventScroll: true });
  }

  return (
    <section
      id='formats'
      aria-labelledby='formats-title'
    >
      <div
        className={`page-width ${styles.section}`}
        data-drag={dragging}
        onDragOver={(event) => {
          if (!event.dataTransfer.types.includes('Files')) return;
          event.preventDefault();
          event.dataTransfer.dropEffect = 'copy';
          setDragging(true);
        }}
        onDragLeave={(event) => {
          if (!(
            event.relatedTarget instanceof Node &&
            event.currentTarget.contains(event.relatedTarget)
          ))
            setDragging(false);
        }}
        onDrop={(event) => {
          event.preventDefault();
          setDragging(false);
          const name = event.dataTransfer.files[0]?.name;
          if (name) {
            setQuery(name);
            input.current?.focus({ preventScroll: true });
          }
        }}
      >
        <div className={styles.lookup}>
          <FileStack />
          <h2
            id='formats-title'
            className='section-heading'
          >
            Supported formats
          </h2>
          <div className={styles.search}>
            <MagnifyingGlassIcon
              size={20}
              aria-hidden
            />
            <input
              type='text'
              ref={input}
              aria-label='Find a format or extension'
              aria-describedby='formats-hint'
              spellCheck={false}
              autoComplete='off'
              placeholder='Try .heic, .cr3, or a filename'
              value={query}
              onChange={(event) => setQuery(event.currentTarget.value)}
              onKeyDown={(event) => {
                if (event.key === 'Escape') clear();
              }}
            />
            {query && (
              <button
                onClick={clear}
                aria-label='Clear format search'
              >
                <XCircleIcon
                  weight='fill'
                  size={21}
                />
              </button>
            )}
          </div>
          <p
            className={styles.hint}
            id='formats-hint'
          >
            <span className={styles.desktopHint}>
              Or drop a file here. Only the filename is checked, right in your
              browser.
            </span>
            <span className={styles.touchHint}>
              Search by format, extension, or filename.
            </span>
          </p>
          <output className='sr-only'>
            {active
              ? results.length
                ? results.map((group) => group.name).join(', ')
                : 'No matching formats'
              : 'All formats'}
          </output>
        </div>
        <div className={styles.list}>
          {results.map(({ name, icon: Icon, summary, formats, detail }) => {
            const title = (
              <>
                <Icon
                  size={24}
                  aria-hidden
                />
                <h3>{name}</h3>
              </>
            );
            const notes = (
              <div className={styles.detail}>
                <p>{detail}</p>
                {formats.length > 0 && (
                  <dl>
                    {formats.map(([label, suffixes]) => (
                      <div key={label}>
                        <dt>{label}</dt>
                        <dd>
                          {suffixes
                            .split(' ')
                            .map((ext) => '.' + ext)
                            .join(' ')}
                        </dd>
                      </div>
                    ))}
                  </dl>
                )}
              </div>
            );
            return active ? (
              <div
                key={name}
                className={styles.result}
              >
                {title}
                {notes}
              </div>
            ) : (
              <details key={name}>
                <summary>
                  {title}
                  <CaretDownIcon
                    size={17}
                    aria-hidden
                  />
                  <span>{summary}</span>
                </summary>
                {notes}
              </details>
            );
          })}
          {!results.length && (
            <div className={styles.empty}>
              <FileMagnifyingGlassIcon
                size={36}
                aria-hidden
              />
              <h3>We couldn’t match that file type.</h3>
              <p>
                Try an extension like .jpg or .cr3. To check your Mac’s
                available readers, open {formatMenu} in Focal.
              </p>
              <button onClick={clear}>Show all formats</button>
            </div>
          )}
          {results.length > 0 && (
            <p className={styles.note}>
              Available formats vary by Mac. Check <strong>{formatMenu}</strong>{' '}
              in Focal.
            </p>
          )}
        </div>
      </div>
    </section>
  );
}
