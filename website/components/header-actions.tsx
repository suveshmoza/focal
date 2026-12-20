'use client';

import {
  ApertureIcon,
  ExportIcon,
  FilmStripIcon,
  MagnifyingGlassIcon,
  MoonIcon,
  SunIcon,
  StackIcon,
  SidebarIcon,
} from '@phosphor-icons/react/ssr';
import { useTheme } from 'next-themes';
import { Dialog } from 'radix-ui';
import { useState } from 'react';

import { Modal } from './ui/modal';

const shortcuts = {
  Library: [
    ['Open files', '⌘', 'O'],
    ['Add a folder', '⇧', '⌘', 'O'],
    ['New album', '⌘', 'N'],
    ['Favorite selection', 'F'],
    ['Search filenames', '⌘', 'F'],
    ['Search by metadata', '⇧', '⌘', 'F'],
    ['New window', '⌥', '⌘', 'N'],
    ['Open selection in new window', '⌘', 'Return'],
    ['Reveal in Finder', '⌘', 'R'],
    ['Move to Trash', '⌘', '⌫'],
    ['Settings', '⌘', ','],
  ],
  Viewer: [
    ['Previous or next photo', '←', '→'],
    ['Show or hide filmstrip', '⌥', '⌘', 'S'],
    ['Immersive mode', 'Tab'],
    ['Start slideshow', '⌥', '⌘', 'P'],
    ['Play or pause', 'Space'],
    ['Zoom to fit', '⌘', '0'],
    ['Actual size', '⌘', '1'],
    ['Photo info', '⌘', 'I'],
    ['Back to library', '⌘', '['],
  ],
  'Editing and export': [
    ['Edit photo or current frame', '⌘', 'E'],
    ['Crop and straighten', '⌘', 'K'],
    ['Compare with original', 'Hold M'],
    ['Rotate left', '⌘', 'L'],
    ['Rotate right', '⇧', '⌘', 'L'],
    ['Undo', '⌘', 'Z'],
    ['Redo', '⇧', '⌘', 'Z'],
    ['Copy image', '⌘', 'C'],
    ['Export selection', '⇧', '⌘', 'E'],
    ['Print', '⌘', 'P'],
  ],
};

const updates = [
  {
    icon: StackIcon,
    name: 'Albums and favorites',
    text: 'Pull together a set from different folders. Mark your picks with F and drag them into albums.',
  },
  {
    icon: MagnifyingGlassIcon,
    name: 'Metadata search',
    text: 'Find photos by camera, lens, ISO, dimensions, or capture date. Combine your search with Finder tags and filters.',
  },
  {
    icon: FilmStripIcon,
    name: 'Filmstrip and slideshows',
    text: 'Jump between frames, press Tab to hide the controls, or shuffle your selection in a full-screen slideshow.',
  },
  {
    icon: ApertureIcon,
    name: 'RAW and motion',
    text: 'Open camera RAW files supported by your Mac, play videos and Live Photos, or save a frame from an animated GIF or WebP to edit.',
  },
  {
    icon: ExportIcon,
    name: 'Straightening and batch export',
    text: 'Level horizons to a tenth of a degree. Export a whole set with the same size, format, and privacy settings.',
  },
  {
    icon: SidebarIcon,
    name: 'More ways to work on Mac',
    text: 'Browse side by side in independent windows. Open recent items from the menu bar, drag photos to another app, or print an edited copy.',
  },
];

export function WhatsNew() {
  return (
    <Dialog.Root>
      <Dialog.Trigger className='updates-link'>
        <span aria-hidden />
        What’s new
      </Dialog.Trigger>
      <Modal
        title='What’s new in Focal'
        description='Highlights from the latest Mac preview.'
      >
        <div className='space-y-5'>
          {updates.map(({ icon: Icon, name, text }) => (
            <div
              className='flex items-start gap-4'
              key={name}
            >
              <Icon
                aria-hidden
                size={23}
                className='text-accent shrink-0'
              />
              <div>
                <h3 className='font-semibold'>{name}</h3>
                <p className='text-muted mt-1 text-[15px]'>{text}</p>
              </div>
            </div>
          ))}
        </div>
      </Modal>
    </Dialog.Root>
  );
}

export function Shortcuts() {
  const [query, setQuery] = useState('');
  const filtered = Object.entries(shortcuts)
    .map(([title, rows]) => ({
      title,
      rows: rows.filter((row) =>
        [title, ...row]
          .join(' ')
          .toLowerCase()
          .includes(query.trim().toLowerCase()),
      ),
    }))
    .filter((group) => group.rows.length);
  return (
    <Dialog.Root
      onOpenChange={(open) => {
        if (!open) setQuery('');
      }}
    >
      <Dialog.Trigger className='nav-link'>Shortcuts</Dialog.Trigger>
      <Modal
        title='Keyboard shortcuts'
        description='Keyboard commands in Focal for Mac.'
      >
        <label className='shortcut-search'>
          <MagnifyingGlassIcon
            size={19}
            aria-hidden
          />
          <input
            aria-label='Find a keyboard shortcut'
            type='search'
            placeholder='Search commands'
            value={query}
            onChange={(e) => setQuery(e.currentTarget.value)}
          />
        </label>
        {!filtered.length && (
          <p className='text-muted mt-4'>
            No matching commands. Try “crop” or “export”.
          </p>
        )}
        {filtered.map(({ title: group, rows }) => (
          <section
            key={group}
            className='mt-6'
          >
            <h3 className='text-accent mb-4 font-semibold'>{group}</h3>
            <dl className='space-y-3 text-[15px]'>
              {rows.map(([name, ...keys]) => (
                <div
                  key={name}
                  className='flex items-center justify-between gap-3'
                >
                  <dt>{name}</dt>
                  <dd className='flex gap-1.5'>
                    {keys.map((key) => (
                      <kbd key={key}>{key}</kbd>
                    ))}
                  </dd>
                </div>
              ))}
            </dl>
          </section>
        ))}
      </Modal>
    </Dialog.Root>
  );
}

export function HeaderActions() {
  return (
    <nav aria-label='Main'>
      <a
        className='nav-link'
        href='#formats'
      >
        Formats
      </a>
      <a
        className='nav-link'
        href='#features'
      >
        Features
      </a>
      <a
        className='nav-link edit-link'
        href='#edit'
      >
        Editor
      </a>
      <Shortcuts />
      <a
        className='nav-link'
        href='#faq'
      >
        FAQ
      </a>
      <WhatsNew />
    </nav>
  );
}

export function ThemeToggle() {
  const { resolvedTheme, setTheme } = useTheme();
  return (
    <button
      className='hover:bg-ink/10 grid size-10 place-items-center rounded-full'
      onClick={() => setTheme(resolvedTheme === 'dark' ? 'light' : 'dark')}
      aria-label='Toggle light and dark mode'
    >
      <MoonIcon
        className='dark:hidden'
        size={20}
      />
      <SunIcon
        className='hidden dark:block'
        size={21}
      />
    </button>
  );
}
