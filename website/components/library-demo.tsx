'use client';

import {
  CaretDownIcon,
  CaretLeftIcon,
  CaretRightIcon,
  FolderSimpleIcon,
  FunnelSimpleIcon,
  GridFourIcon,
  GridNineIcon,
  HeartIcon,
  ImagesSquareIcon,
  MagnifyingGlassIcon,
  SlidersHorizontalIcon,
  StackSimpleIcon,
  XCircleIcon,
} from '@phosphor-icons/react/ssr';
import Image from 'next/image';
import { Popover } from 'radix-ui';
import { useEffect, useLayoutEffect, useRef, useState } from 'react';

import { albums, initialFavorites, type Photo, photos } from './library-data';
import { photos as covers } from './photos';
import { useStudio } from './studio';

import styles from './library-demo.module.css';

const all = 'All Photos';
const groups = {
  Library: [all, 'Favorites'],
  Albums: Object.keys(albums),
  Folders: [...new Set(photos.map((photo) => photo.folder))].toSorted(),
};
const blank = { lens: '', iso: '', since: '' };
const dateFormat = new Intl.DateTimeFormat('en-US', {
  dateStyle: 'medium',
  timeZone: 'UTC',
});
const total = (n: number) => (n === 1 ? '1 photo' : `${n} photos`);
const thumbnail = (photo: Photo) => `/library/${photo.id}.webp`;

function coverIndex(photo: Photo) {
  return covers.findIndex(
    (cover) => photo.large === `/photos/${cover.file}.webp`,
  );
}

function previewStyle(
  photo: Photo,
  studio: ReturnType<typeof useStudio>,
  thumb = true,
) {
  const index = coverIndex(photo);
  if (index < 0) return undefined;
  return {
    filter: studio.filterFor(index),
    objectPosition: thumb ? covers[index].position : undefined,
  };
}

function TrafficLights() {
  return (
    <span
      className={styles.lights}
      aria-hidden
    >
      <span />
      <span />
      <span />
    </span>
  );
}

function Filters({
  values,
  onChange,
  count,
}: {
  values: typeof blank;
  onChange: (next: typeof blank) => void;
  count: number;
}) {
  const active = Object.values(values).filter(Boolean).length;
  return (
    <Popover.Root>
      <Popover.Trigger
        aria-label='Filter by metadata'
        title='Filter by metadata'
        className={styles.filter}
        data-active={active > 0}
      >
        <FunnelSimpleIcon
          size={18}
          aria-hidden
          weight={active ? 'fill' : 'bold'}
        />
        <span>Filter</span>
        {active > 0 && <strong>{active}</strong>}
      </Popover.Trigger>
      <Popover.Portal>
        <Popover.Content
          align='end'
          sideOffset={8}
          collisionPadding={12}
          aria-label='Search by metadata'
          className={`${styles.theme} ${styles.menu}`}
        >
          <div className={styles.menuTitle}>Search by metadata</div>
          <label>
            Lens
            <select
              value={values.lens}
              onChange={(e) => onChange({ ...values, lens: e.target.value })}
            >
              <option value=''>Any lens</option>
              <option value='23'>XF 23mm ƒ/1.4</option>
              <option value='35'>XF 35mm ƒ/2</option>
            </select>
          </label>
          <label>
            ISO
            <select
              value={values.iso}
              onChange={(e) => onChange({ ...values, iso: e.target.value })}
            >
              <option value=''>Any ISO</option>
              {[125, 160, 200, 400].map((v) => (
                <option
                  key={v}
                  value={v}
                >
                  Up to {v}
                </option>
              ))}
            </select>
          </label>
          <label>
            Taken since
            <select
              value={values.since}
              onChange={(e) => onChange({ ...values, since: e.target.value })}
            >
              <option value=''>Any date</option>
              <option value='2025-01'>January 2025</option>
              <option value='2026-01'>January 2026</option>
              <option value='2026-09'>September 2026</option>
            </select>
          </label>
          <div className={styles.menuButtons}>
            <button
              disabled={!active}
              onClick={() => onChange(blank)}
            >
              Reset
            </button>
            <Popover.Close aria-live='polite'>
              Show {total(count)}
            </Popover.Close>
          </div>
        </Popover.Content>
      </Popover.Portal>
    </Popover.Root>
  );
}

function Viewer({
  items,
  initial,
  favorites,
  toggleFavorite,
  back,
}: {
  items: Photo[];
  initial: number;
  favorites: string[];
  toggleFavorite: (photo: Photo) => void;
  back: (photo: Photo) => void;
}) {
  const [index, setIndex] = useState(initial);
  const current = items[index];
  const studio = useStudio();
  const editor = coverIndex(current);
  const liked = favorites.includes(current.id);
  const stage = useRef<HTMLDivElement>(null);
  const strip = useRef<HTMLDivElement>(null);
  const returnButton = useRef<HTMLButtonElement>(null);
  const step = (amount: number) =>
    setIndex((i) => (i + amount + items.length) % items.length);

  useLayoutEffect(() => {
    returnButton.current?.focus({ preventScroll: true });
  }, []);
  useLayoutEffect(() => {
    const bar = strip.current;
    const thumb = bar?.children[index] as HTMLElement | undefined;
    if (bar && thumb) {
      if (bar.contains(document.activeElement))
        thumb.focus({ preventScroll: true });
      bar.scrollLeft =
        thumb.offsetLeft + (thumb.offsetWidth - bar.clientWidth) / 2;
    }
  }, [index]);

  useEffect(() => {
    const view = stage.current;
    function handle(e: KeyboardEvent) {
      if (e.metaKey || e.altKey || e.ctrlKey || e.defaultPrevented) return;
      if (e.key === 'ArrowLeft') step(-1);
      else if (e.key === 'ArrowRight') step(1);
      else if (e.key === 'Escape') back(current);
      else if (e.key.toLowerCase() === 'f' && !e.repeat)
        toggleFavorite(current);
      else return;
      e.preventDefault();
    }
    view?.addEventListener('keydown', handle);
    return () => view?.removeEventListener('keydown', handle);
  });

  return (
    <div
      ref={stage}
      className={styles.viewer}
    >
      <div className={styles.viewerBar}>
        <TrafficLights />
        <button
          ref={returnButton}
          aria-label='Back to library'
          title='Back to library (Esc)'
          onClick={() => back(current)}
        >
          <CaretLeftIcon
            size={18}
            weight='bold'
          />
        </button>
        <div
          className={styles.heading}
          aria-live='polite'
        >
          <strong>
            {current.name}
            <span className={styles.extension}>.jpg</span>
          </strong>
          <span>
            {index + 1} of {items.length}
          </span>
        </div>
        {items.length > 1 && (
          <>
            <button
              aria-label='Previous sample photo'
              onClick={() => step(-1)}
            >
              <CaretLeftIcon
                size={18}
                weight='bold'
              />
            </button>
            <button
              aria-label='Next sample photo'
              onClick={() => step(1)}
            >
              <CaretRightIcon
                size={18}
                weight='bold'
              />
            </button>
          </>
        )}
        <button
          aria-label={`Favorite ${current.name}`}
          title='Favorite (F)'
          aria-pressed={liked}
          onClick={() => toggleFavorite(current)}
        >
          <HeartIcon
            size={19}
            weight={liked ? 'fill' : 'bold'}
          />
        </button>
        {editor >= 0 && (
          <a
            href='#edit'
            className={styles.edit}
            aria-label={`Edit ${current.name}`}
            title={`Edit ${current.name}`}
            onClick={() => studio.setEditIndex(editor)}
          >
            <SlidersHorizontalIcon
              size={18}
              weight='bold'
              aria-hidden
            />
            <span>Edit</span>
          </a>
        )}
      </div>
      <div className={styles.canvas}>
        <Image
          key={current.id}
          src={current.large ?? thumbnail(current)}
          style={previewStyle(current, studio, false)}
          alt={current.alt}
          fill
          unoptimized
          loading='eager'
        />
      </div>
      <div className={styles.exif}>
        <span>{dateFormat.format(new Date(current.date))}</span>
        <span>Fujifilm X-T5</span>
        <span>{current.lens}mm</span>
        <span>ISO {current.iso}</span>
      </div>
      <div
        className={styles.strip}
        ref={strip}
      >
        {items.map((photo, i) => (
          <button
            key={photo.id}
            aria-current={index === i}
            tabIndex={index === i ? 0 : -1}
            aria-label={`View ${photo.name}`}
            onClick={() => setIndex(i)}
          >
            <Image
              src={thumbnail(photo)}
              style={previewStyle(photo, studio)}
              width={46}
              height={46}
              alt=''
            />
          </button>
        ))}
      </div>
    </div>
  );
}

export function LibraryDemo() {
  const [scope, setScope] = useState(all);
  const studio = useStudio();
  const [localFavorites, setLocalFavorites] = useState(initialFavorites);
  const favorites = [
    ...localFavorites,
    ...photos
      .filter((photo) => studio.favorites.includes(coverIndex(photo)))
      .map((photo) => photo.id),
  ];
  const [query, setQuery] = useState('');
  const [filters, setFilters] = useState(blank);
  const [size, setSize] = useState(1);
  const [cursor, setCursor] = useState('');
  // Keep the viewer's order stable if a photo is unfavorited while viewing Favorites.
  const [viewer, setViewer] = useState<{
    items: Photo[];
    initial: number;
  } | null>(null);
  const grid = useRef<HTMLDivElement>(null);
  const search = useRef<HTMLInputElement>(null);
  const term = query.toLowerCase().trim();
  const activeSearch = !!term || Object.values(filters).some(Boolean);
  const members = scope === 'Favorites' ? favorites : albums[scope];
  const results = photos.filter(
    (photo) =>
      (scope === all ||
        photo.folder === scope ||
        members?.includes(photo.id)) &&
      (photo.name + '.jpg').toLowerCase().includes(term) &&
      (!filters.lens || photo.lens === Number(filters.lens)) &&
      (!filters.iso || photo.iso <= Number(filters.iso)) &&
      photo.date >= filters.since,
  );

  // A single tab stop per action keeps the grid manageable for keyboard users.
  const activeTile = results.some((photo) => photo.id === cursor)
    ? cursor
    : results[0]?.id;
  function tileKey(
    event: React.KeyboardEvent<HTMLButtonElement>,
    index: number,
  ) {
    if (event.altKey || event.metaKey || event.ctrlKey || !grid.current) return;
    if (event.key.toLowerCase() === 'f' && !event.repeat) {
      toggleFavorite(results[index]);
      return;
    }
    if (!event.key.startsWith('Arrow')) return;
    event.preventDefault();
    const columns = Number(
      getComputedStyle(grid.current).getPropertyValue('--count'),
    );
    const deltas: Record<string, number> = {
      ArrowLeft: -1,
      ArrowRight: 1,
      ArrowUp: -columns,
      ArrowDown: columns,
    };
    const target = grid.current.children[index + deltas[event.key]];
    target?.querySelector<HTMLButtonElement>('[data-id]')?.focus();
  }

  function toggleFavorite(photo: Photo) {
    const index = coverIndex(photo);
    if (index >= 0) {
      studio.favorite(index);
      return;
    }
    const { id } = photo;
    setLocalFavorites((list) =>
      list.includes(id) ? list.filter((item) => item !== id) : [...list, id],
    );
  }

  function back(photo: Photo) {
    setViewer(null);
    requestAnimationFrame(() => {
      const button = grid.current?.querySelector<HTMLButtonElement>(
        `[data-id="${photo.id}"]`,
      );
      (button ?? search.current)?.focus({ preventScroll: true });
      if (button && grid.current) {
        const container = grid.current;
        const y = button.parentElement?.offsetTop ?? button.offsetTop;
        if (
          y < container.scrollTop ||
          y + button.offsetHeight > container.scrollTop + container.clientHeight
        ) {
          container.scrollTop =
            y - (container.clientHeight - button.offsetHeight) / 2;
        }
      }
    });
  }

  return (
    <section
      className={`${styles.theme} ${styles.demo}`}
      aria-label='Focal sample library'
    >
      <div className={styles.window}>
        <div
          className={styles.browser}
          inert={!!viewer}
        >
          <div className={styles.sidebar}>
            <TrafficLights />
            {Object.entries(groups).map(([group, options]) => (
              <div
                key={group}
                className={styles.group}
              >
                <div className={styles.category}>{group}</div>
                {options.map((name) => {
                  const Icon =
                    name === all
                      ? ImagesSquareIcon
                      : name === 'Favorites'
                        ? HeartIcon
                        : group === 'Albums'
                          ? StackSimpleIcon
                          : FolderSimpleIcon;
                  return (
                    <button
                      key={name}
                      aria-pressed={scope === name}
                      onClick={() => setScope(name)}
                    >
                      <Icon
                        size={17}
                        aria-hidden
                        weight={scope === name ? 'bold' : 'regular'}
                      />
                      {name}
                      {name === 'Favorites' && <span>{favorites.length}</span>}
                    </button>
                  );
                })}
              </div>
            ))}
          </div>
          <div className={styles.main}>
            <div className={styles.toolbar}>
              <TrafficLights />
              <div className={styles.heading}>
                <strong>
                  {scope}
                  <CaretDownIcon
                    size={14}
                    weight='bold'
                    aria-hidden
                  />
                </strong>
                <span aria-live='polite'>{total(results.length)}</span>
                <select
                  aria-label='Choose album or folder'
                  value={scope}
                  onChange={(e) => setScope(e.target.value)}
                >
                  {Object.entries(groups).map(([group, options]) => (
                    <optgroup
                      label={group}
                      key={group}
                    >
                      {options.map((name) => (
                        <option key={name}>{name}</option>
                      ))}
                    </optgroup>
                  ))}
                </select>
              </div>
              <label className={styles.zoom}>
                <GridNineIcon
                  size={14}
                  weight='fill'
                  aria-hidden
                />
                <input
                  type='range'
                  min={0}
                  max={2}
                  value={size}
                  aria-label='Thumbnail size'
                  aria-valuetext={['Small', 'Medium', 'Large'][size]}
                  onChange={(e) => setSize(e.target.valueAsNumber)}
                />
                <GridFourIcon
                  size={18}
                  weight='fill'
                  aria-hidden
                />
              </label>
              <Filters
                values={filters}
                count={results.length}
                onChange={setFilters}
              />
              <div className={styles.search}>
                <MagnifyingGlassIcon
                  size={17}
                  aria-hidden
                  weight='bold'
                />
                <input
                  ref={search}
                  type='search'
                  aria-label='Search filenames'
                  placeholder='Search filenames'
                  value={query}
                  onChange={(e) => setQuery(e.target.value)}
                />
                {query && (
                  <button
                    aria-label='Clear filename search'
                    onClick={() => {
                      setQuery('');
                      search.current?.focus();
                    }}
                  >
                    <XCircleIcon
                      size={17}
                      weight='fill'
                    />
                  </button>
                )}
              </div>
            </div>
            <div
              key={[
                scope,
                query,
                filters.lens,
                filters.iso,
                filters.since,
              ].join('/')}
              className={styles.grid}
              ref={grid}
              data-size={size}
            >
              {results.map((photo, i) => {
                const liked = favorites.includes(photo.id);
                return (
                  <div
                    key={photo.id}
                    className={styles.tile}
                  >
                    <button
                      data-id={photo.id}
                      tabIndex={photo.id === activeTile ? 0 : -1}
                      onFocus={() => setCursor(photo.id)}
                      aria-keyshortcuts='F ArrowUp ArrowRight ArrowDown ArrowLeft'
                      className={styles.open}
                      aria-label={`Open ${photo.name}.jpg`}
                      onClick={() => setViewer({ items: results, initial: i })}
                      onKeyDown={(e) => tileKey(e, i)}
                    >
                      <Image
                        src={thumbnail(photo)}
                        style={previewStyle(photo, studio)}
                        alt={photo.alt}
                        width={354}
                        height={354}
                        sizes={
                          size === 2
                            ? '232px'
                            : '(max-width: 600px) 116px, 152px'
                        }
                      />
                      <span>{photo.name}.jpg</span>
                    </button>
                    <button
                      className={styles.favorite}
                      tabIndex={photo.id === activeTile ? 0 : -1}
                      onFocus={() => setCursor(photo.id)}
                      onKeyDown={(e) => tileKey(e, i)}
                      aria-label={`Favorite ${photo.name}`}
                      aria-pressed={liked}
                      onClick={() => toggleFavorite(photo)}
                    >
                      <HeartIcon
                        weight={liked ? 'fill' : 'bold'}
                        size={16}
                      />
                    </button>
                  </div>
                );
              })}
              {!results.length && (
                <div className={styles.empty}>
                  {activeSearch ? (
                    <MagnifyingGlassIcon
                      size={32}
                      aria-hidden
                    />
                  ) : (
                    <HeartIcon
                      size={32}
                      aria-hidden
                    />
                  )}
                  <strong>
                    {activeSearch ? 'No matching photos' : 'No favorites yet'}
                  </strong>
                  <button
                    onClick={() => {
                      if (activeSearch) {
                        setFilters(blank);
                        setQuery('');
                      } else setScope(all);
                    }}
                  >
                    {activeSearch
                      ? 'Clear search and filters'
                      : 'Show all photos'}
                  </button>
                </div>
              )}
            </div>
          </div>
        </div>
        {viewer && (
          <Viewer
            {...viewer}
            favorites={favorites}
            toggleFavorite={toggleFavorite}
            back={back}
          />
        )}
      </div>
    </section>
  );
}
