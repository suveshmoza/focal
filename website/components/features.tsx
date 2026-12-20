'use client';

import {
  ArrowLeftIcon,
  ArrowRightIcon,
  CalendarDotsIcon,
  CropIcon,
  FolderOpenIcon,
  FilmStripIcon,
  MagnifyingGlassIcon,
  PlayIcon,
  SlidersHorizontalIcon,
} from '@phosphor-icons/react/ssr';
import Image from 'next/image';
import { Dialog } from 'radix-ui';
import { useState } from 'react';

import { Loupe } from './loupe';
import { Button } from './ui/button';
import { Modal } from './ui/modal';

const features = [
  {
    title: 'Folders, albums, and favorites',
    detail:
      'Bring folders from your Mac and external drives into one view. Press F to mark a favorite or drag photos into albums. Every file stays in place.',
    shot: 'grid',
    label: 'Albums',
    alt: 'All Photos with favorite hearts, albums, and folders in the sidebar',
    icon: FolderOpenIcon,
  },
  {
    title: 'Browse by date',
    detail:
      'Jump to a year or a month. Focal uses the date you took the photo, or the date the file changed if the capture date is missing.',
    shot: 'timeline',
    label: 'Timeline',
    alt: 'Monthly photo covers in Focal’s timeline',
    icon: CalendarDotsIcon,
  },
  {
    title: 'Search by camera or lens',
    detail:
      'Combine camera, lens, ISO, pixel dimensions, and capture dates with a filename or Finder tag. See how many photos match as you type.',
    shot: 'search',
    label: 'Search',
    alt: 'Metadata search with 11 matches for a Fujifilm camera, lens, ISO limit, and date range',
    icon: MagnifyingGlassIcon,
  },
  {
    title: 'Filmstrip and slideshow',
    detail:
      'Skim a shoot with the filmstrip, then press Tab to hide the controls. Play your picks full screen with adjustable timing, shuffle, and repeat.',
    shot: 'filmstrip',
    label: 'Filmstrip',
    alt: 'A red canoe on Moraine Lake with a strip of nearby photos below',
    icon: FilmStripIcon,
  },
  {
    title: 'Light and color',
    detail:
      'Follow the RGB histogram as you adjust exposure, contrast, highlights, shadows, saturation, temperature, and tint. Hold M to see the original.',
    shot: 'editor',
    label: 'Adjust',
    alt: 'Manarola in the editor with a color histogram and adjustment sliders',
    icon: SlidersHorizontalIcon,
  },
  {
    title: 'Crop and straighten',
    detail:
      'Rotate, flip, or crop to a favorite ratio. Level the horizon to 0.1° and Focal trims the empty corners. Revisit any edit or revert to the original.',
    shot: 'crop',
    label: 'Crop',
    alt: 'Crop guides framing an Atlantic puffin beside the straighten controls',
    icon: CropIcon,
  },
];

function Screenshot({ index }: { index: number }) {
  return (
    <span className='app-shot relative block aspect-[120/77] w-full'>
      <Image
        alt={features[index].alt}
        src={`/captures/${features[index].shot}.webp`}
        fill
        unoptimized
        loading='eager'
        draggable={false}
      />
    </span>
  );
}

function Tour({
  startIndex = 0,
  children,
}: {
  startIndex?: number;
  children: React.ReactNode;
}) {
  const [index, setIndex] = useState(startIndex);
  const [open, setOpen] = useState(false);
  const last = index === features.length - 1;
  const step = (delta: number) =>
    setIndex((i) => Math.max(0, Math.min(features.length - 1, i + delta)));
  return (
    <Dialog.Root
      open={open}
      onOpenChange={(value) => {
        if (value) setIndex(startIndex);
        setOpen(value);
      }}
    >
      <Dialog.Trigger asChild>{children}</Dialog.Trigger>
      <Modal
        wide
        title={`Inside Focal · ${index + 1} of ${features.length}`}
        onStep={step}
        description='A tour of Focal for Mac. Use the arrow keys to move between features.'
      >
        <div className='tour-shot mx-auto'>
          <Loupe
            key={index}
            src={`/captures/${features[index].shot}.webp`}
          >
            <Screenshot index={index} />
          </Loupe>
        </div>
        <div className='mt-6 flex flex-wrap items-start justify-between gap-5 sm:flex-nowrap'>
          <div
            aria-live='polite'
            className='max-w-2xl'
          >
            <h3 className='text-xl font-semibold tracking-tight'>
              {features[index].title}
            </h3>
            <p className='text-muted mt-1'>{features[index].detail}</p>
          </div>
          <div className='flex items-center gap-3'>
            <Button
              variant='secondary'
              size='icon'
              disabled={!index}
              onClick={() => step(-1)}
              aria-label='Previous feature'
            >
              <ArrowLeftIcon size={20} />
            </Button>
            <Button onClick={() => (last ? setOpen(false) : step(1))}>
              {last ? (
                'Done'
              ) : (
                <>
                  Next <ArrowRightIcon size={18} />
                </>
              )}
            </Button>
          </div>
        </div>
      </Modal>
    </Dialog.Root>
  );
}

export function TourButton() {
  return (
    <Tour>
      <Button
        size='action'
        variant='secondary'
      >
        <PlayIcon
          weight='fill'
          size={16}
          aria-hidden
        />
        Quick tour
      </Button>
    </Tour>
  );
}

export function TourChapters() {
  return (
    <fieldset
      className='chapters'
      aria-label='Mac app tour'
    >
      {features.map(({ title, label, icon: Icon }, index) => (
        <Tour
          key={title}
          startIndex={index}
        >
          <button aria-label={`${label} in the Mac app`}>
            <Icon
              size={22}
              aria-hidden
            />
            {label}
          </button>
        </Tour>
      ))}
    </fieldset>
  );
}
