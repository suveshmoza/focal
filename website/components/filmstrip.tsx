'use client';

import {
  ArrowsOutSimpleIcon,
  CaretLeftIcon,
  CaretRightIcon,
  HeartIcon,
  PauseIcon,
  PlayIcon,
  SlidersHorizontalIcon,
  XIcon,
} from '@phosphor-icons/react/ssr';
import { useInView } from 'motion/react';
import Image from 'next/image';
import { Dialog } from 'radix-ui';
import {
  type CSSProperties,
  type ReactNode,
  useCallback,
  useEffect,
  useRef,
  useState,
} from 'react';

import { Loupe } from './loupe';
import { PhotoTransition } from './photo-transition';
import { photos, initial } from './photos';
import { useStudio } from './studio';

const wrap = (index: number) => (index + photos.length) % photos.length;
const coverInterval = 6000;
const fadeDuration = { automatic: 0.85, manual: 0.28 };

function coverLayer(index: number, image: ReactNode) {
  return (
    <span
      className='backdrop'
      data-photo={photos[index].file}
    >
      <span className='negative'>{image}</span>
    </span>
  );
}

function Photograph({
  index,
  cover,
}: {
  index: number;
  cover?: keyof typeof fadeDuration;
}) {
  const { filterFor } = useStudio();
  return (
    <PhotoTransition
      index={index}
      duration={cover ? fadeDuration[cover] : undefined}
      wrapImage={cover ? coverLayer : undefined}
      imageProps={(layer) => ({
        fill: true,
        unoptimized: true,
        preload: layer === initial,
        loading: layer === initial ? undefined : 'eager',
        draggable: false,
        src: `/photos/${photos[layer].file}.webp`,
        alt: photos[layer].alt,
        style: {
          '--subject': photos[layer].position,
          filter: filterFor(layer),
        } as CSSProperties,
      })}
    />
  );
}

export function Filmstrip({ children }: { children: ReactNode }) {
  const { favorites, favorite, setEditIndex, filterFor } = useStudio();
  const [{ index, automatic }, setSlide] = useState({
    index: initial,
    automatic: false,
  });
  const [magnified, setMagnified] = useState(false);
  const [expanded, setExpanded] = useState(false);
  const [playing, setPlaying] = useState(false);
  const [coverPlaying, setCoverPlaying] = useState(true);
  const [hovered, setHovered] = useState(false);
  const [focused, setFocused] = useState(false);
  const [hidden, setHidden] = useState(false);
  const cover = useRef<HTMLDivElement>(null);
  const visible = useInView(cover, { amount: 0.5 });
  const touch = useRef<{ x: number; y: number } | null>(null);

  const photo = photos[index];
  const playbackLabel = coverPlaying
    ? 'Pause cover slideshow'
    : 'Play cover slideshow';
  const liked = favorites.includes(index);
  const select = useCallback((i: number) => {
    setPlaying(false);
    setMagnified(false);
    setSlide({ index: wrap(i), automatic: false });
  }, []);

  const holdCover = {
    onPointerEnter(event: React.PointerEvent) {
      if (event.pointerType === 'mouse') setHovered(true);
    },
    onPointerLeave() {
      setHovered(false);
    },
    onFocus(event: React.FocusEvent) {
      setFocused(event.target.matches(':focus-visible'));
    },
    onBlur() {
      setFocused(false);
    },
  };

  useEffect(() => {
    const motion = window.matchMedia('(prefers-reduced-motion: reduce)');
    const updateMotion = () => setCoverPlaying(!motion.matches);
    const updateVisibility = () => setHidden(document.hidden);
    updateMotion();
    updateVisibility();
    motion.addEventListener('change', updateMotion);
    document.addEventListener('visibilitychange', updateVisibility);
    return () => {
      motion.removeEventListener('change', updateMotion);
      document.removeEventListener('visibilitychange', updateVisibility);
    };
  }, []);

  const cycling =
    coverPlaying && visible && !hidden && !expanded && !hovered && !focused;
  useEffect(() => {
    if (!cycling && !playing) return;
    const timer = window.setInterval(
      () => {
        if (!playing && document.querySelector('[role="dialog"]')) return;
        setSlide({ index: wrap(index + 1), automatic: true });
      },
      playing ? 5000 : coverInterval,
    );
    return () => window.clearInterval(timer);
  }, [cycling, playing, index]);

  useEffect(() => {
    function onKey(event: KeyboardEvent) {
      const onThumbnail =
        document.activeElement?.hasAttribute('data-thumbnail');
      if (!visible && !expanded && !onThumbnail) return;
      if (
        event.altKey ||
        event.ctrlKey ||
        event.metaKey ||
        event.defaultPrevented
      )
        return;
      if (
        event.target instanceof Element &&
        event.target.closest('input,textarea,[contenteditable]')
      )
        return;
      if (!expanded && document.querySelector('[role="dialog"]')) return;
      if (event.key === 'ArrowLeft' || event.key === 'ArrowRight') {
        event.preventDefault();
        const next = wrap(index + (event.key === 'ArrowLeft' ? -1 : 1));
        select(next);
        if (onThumbnail) {
          cover.current
            ?.querySelector<HTMLButtonElement>(`[data-thumbnail="${next}"]`)
            ?.focus({ preventScroll: true });
        }
      } else if (event.key.toLowerCase() === 'f' && !event.repeat) {
        favorite(index);
      }
    }
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [visible, expanded, index, favorite, select]);

  const swipe = {
    onTouchStart(event: React.TouchEvent) {
      const finger = event.touches[0];
      touch.current =
        event.touches.length === 1
          ? { x: finger.clientX, y: finger.clientY }
          : null;
    },
    onTouchEnd(event: React.TouchEvent) {
      if (!touch.current) return;
      const finger = event.changedTouches[0];
      const dx = finger.clientX - touch.current.x;
      const dy = finger.clientY - touch.current.y;
      touch.current = null;
      if (Math.abs(dx) > Math.max(48, Math.abs(dy) * 1.5))
        select(index + (dx > 0 ? -1 : 1));
    },
  };

  const heart = (
    <button
      className='glass circle heart'
      aria-label='Favorite photo'
      title='Favorite photo (F)'
      aria-pressed={liked}
      onClick={() => favorite(index)}
    >
      <HeartIcon
        size={22}
        weight={liked ? 'fill' : 'regular'}
      />
    </button>
  );
  const previous = (
    <button
      className='glass circle'
      onClick={() => select(index - 1)}
      aria-label='Previous photo'
    >
      <CaretLeftIcon
        size={20}
        weight='bold'
      />
    </button>
  );
  const next = (
    <button
      className='glass circle'
      onClick={() => select(index + 1)}
      aria-label='Next photo'
    >
      <CaretRightIcon
        size={20}
        weight='bold'
      />
    </button>
  );

  return (
    <Dialog.Root
      open={expanded}
      onOpenChange={(open) => {
        setPlaying(false);
        setMagnified(false);
        setExpanded(open);
      }}
    >
      <div
        className='cover'
        ref={cover}
        id='home'
        {...swipe}
      >
        <div className='cover-art'>
          <Photograph
            index={index}
            cover={automatic ? 'automatic' : 'manual'}
          />
        </div>
        {children}
        <div className='cover-width photo-controls'>
          <button
            className='glass circle cover-playback'
            aria-label={playbackLabel}
            title={playbackLabel}
            onClick={() => setCoverPlaying(!coverPlaying)}
          >
            {coverPlaying ? (
              <PauseIcon
                size={19}
                weight='fill'
              />
            ) : (
              <PlayIcon
                size={19}
                weight='fill'
              />
            )}
            {cycling && (
              <svg
                key={index}
                className='cover-progress'
                viewBox='0 0 44 44'
                aria-hidden
                style={{ animationDuration: `${coverInterval}ms` }}
              >
                <circle
                  cx='22'
                  cy='22'
                  r='21'
                  fill='none'
                  stroke='currentColor'
                  strokeWidth='2'
                  pathLength='1'
                  strokeDasharray='1'
                />
              </svg>
            )}
          </button>
          <fieldset
            className='strip'
            aria-label='Sample photos'
            {...holdCover}
          >
            {previous}
            <div className='glass thumbnails'>
              {photos.map(({ file, title, position }, i) => (
                <button
                  key={file}
                  data-thumbnail={i}
                  className='thumbnail'
                  aria-current={index === i ? 'true' : undefined}
                  aria-label={`Show ${title}`}
                  tabIndex={index === i ? 0 : -1}
                  title={title}
                  onClick={() => select(i)}
                >
                  <Image
                    src={`/photos/${file}.webp`}
                    alt=''
                    fill
                    sizes='80px'
                    draggable={false}
                    style={{ objectPosition: position, filter: filterFor(i) }}
                  />
                  {favorites.includes(i) && (
                    <HeartIcon
                      size={13}
                      weight='fill'
                      aria-hidden
                    />
                  )}
                </button>
              ))}
            </div>
            {next}
          </fieldset>
          <div
            className='photo-actions'
            {...holdCover}
          >
            {heart}
            <a
              className='glass circle'
              href='#edit'
              title='Edit this photo'
              aria-label='Edit this photo'
              onClick={() => setEditIndex(index)}
            >
              <SlidersHorizontalIcon size={22} />
            </a>
            <Dialog.Trigger
              className='glass circle'
              aria-label='Expand photo'
              title='Expand photo'
            >
              <ArrowsOutSimpleIcon
                size={21}
                weight='bold'
              />
            </Dialog.Trigger>
          </div>
        </div>
      </div>
      <Dialog.Portal>
        <Dialog.Overlay className='fixed inset-0 z-20 bg-black' />
        <Dialog.Content
          className='lightbox'
          {...(magnified ? {} : swipe)}
        >
          <div className='lightbox-photo'>
            <Loupe
              magnified={magnified}
              src={`/photos/${photo.file}.webp`}
              filter={filterFor(index)}
              onZoom={(on) => {
                setMagnified(on);
                if (on) setPlaying(false);
              }}
            >
              <Photograph index={index} />
            </Loupe>
          </div>
          <Dialog.Title aria-live={playing ? 'off' : 'polite'}>
            {photo.title}
          </Dialog.Title>
          <Dialog.Description className='sr-only'>
            Use the left and right arrows to browse. Click the photo to magnify
            it. Press F to mark a favorite or Escape to close.
          </Dialog.Description>
          <Dialog.Close
            className='glass circle'
            aria-label='Close'
          >
            <XIcon size={20} />
          </Dialog.Close>
          <div className='flex gap-3'>
            {previous}
            <button
              className='glass circle'
              aria-label={playing ? 'Pause slideshow' : 'Play slideshow'}
              onClick={() => {
                setMagnified(false);
                setPlaying(!playing);
              }}
            >
              {playing ? (
                <PauseIcon
                  weight='fill'
                  size={20}
                />
              ) : (
                <PlayIcon
                  weight='fill'
                  size={20}
                />
              )}
            </button>
            {next}
            {heart}
          </div>
        </Dialog.Content>
      </Dialog.Portal>
    </Dialog.Root>
  );
}
