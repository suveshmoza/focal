'use client';

import {
  ArrowCounterClockwiseIcon,
  DownloadSimpleIcon,
  HeartIcon,
  SlidersHorizontalIcon,
  SquareHalfIcon,
} from '@phosphor-icons/react/ssr';
import Image from 'next/image';
import { useEffect, useRef, useState } from 'react';

import { PhotoTransition } from './photo-transition';
import { photos } from './photos';
import { colorMatrix, original, useStudio } from './studio';

import styles from './adjust-demo.module.css';

const channels = ['#ff545a', '#4ced7e', '#3c99ff'];
const controls = [
  ['Exposure', 2],
  ['Contrast', 0.5],
  ['Saturation', 1],
  ['Temperature', 1],
] as const;

function sample(image: HTMLImageElement) {
  const canvas = document.createElement('canvas');
  canvas.width = 192;
  canvas.height = 128;
  const context = canvas.getContext('2d');
  if (!context) return;
  context.imageSmoothingEnabled = false;
  context.drawImage(image, 0, 0, canvas.width, canvas.height);
  return context.getImageData(0, 0, canvas.width, canvas.height).data;
}

function Histogram({
  pixels,
  matrix,
}: {
  pixels?: Uint8ClampedArray;
  matrix: number[][];
}) {
  const bins = matrix.map(([r, g, b, , bias]) => {
    const counts = new Uint16Array(128);
    if (pixels) {
      for (let i = 0; i < pixels.length; i += 4) {
        const value = Math.round(
          pixels[i] * r + pixels[i + 1] * g + pixels[i + 2] * b + bias * 255,
        );
        counts[Math.min(255, Math.max(0, value)) >> 1]++;
      }
    }
    return counts;
  });
  // Keep midtones legible even if the ends clip.
  const peak = Math.max(
    1,
    ...bins.map((channel) => Math.max(...channel.subarray(1, -1))),
  );
  return (
    <svg
      className={styles.histogram}
      role='img'
      aria-label='RGB histogram of the photo preview'
      viewBox='0 0 127 60'
      preserveAspectRatio='none'
    >
      <path
        d='M32 0v60M64 0v60M96 0v60'
        stroke='#ffffff20'
        strokeWidth='0.5'
      />
      {bins.map((channel, i) => (
        <path
          key={i}
          d={`M0 60 ${Array.from(
            channel,
            (n, x) =>
              `L${x} ${Math.max(0, 60 - 58 * Math.sqrt(n / peak)).toFixed(1)}`,
          ).join(' ')} L127 60`}
          fill={channels[i]}
          stroke={channels[i]}
          fillOpacity='0.55'
          strokeWidth='0.8'
          vectorEffect='non-scaling-stroke'
        />
      ))}
    </svg>
  );
}

// Read the full-size WebP and apply the matrix directly for browsers that
// lack support for SVG filters on canvas.
async function saveJPEG(photo: (typeof photos)[number], edit: typeof original) {
  const image = new window.Image();
  image.src = `/photos/${photo.file}.webp`;
  await image.decode();
  const canvas = document.createElement('canvas');
  canvas.width = image.naturalWidth;
  canvas.height = image.naturalHeight;
  const context = canvas.getContext('2d');
  if (!context) throw new Error('Canvas unavailable');
  context.drawImage(image, 0, 0);
  const frame = context.getImageData(0, 0, canvas.width, canvas.height);
  const data = frame.data;
  const [red, green, blue] = colorMatrix(edit);
  for (let i = 0; i < data.length; i += 4) {
    const r = data[i],
      g = data[i + 1],
      b = data[i + 2];
    data[i] = red[0] * r + red[1] * g + red[2] * b + red[4] * 255;
    data[i + 1] = green[0] * r + green[1] * g + green[2] * b + green[4] * 255;
    data[i + 2] = blue[0] * r + blue[1] * g + blue[2] * b + blue[4] * 255;
  }
  context.putImageData(frame, 0, 0);
  const blob = await new Promise<Blob | null>((resolve) =>
    canvas.toBlob(resolve, 'image/jpeg', 0.95),
  );
  if (!blob) throw new Error('JPEG encoding failed');
  const link = document.createElement('a');
  link.href = URL.createObjectURL(blob);
  link.download = `Focal-${photo.title.replace(/[^a-z0-9]+/gi, '-')}.jpg`;
  link.click();
  window.setTimeout(() => URL.revokeObjectURL(link.href), 30_000);
}

function Samples() {
  const { editIndex, setEditIndex, favorites, filterFor } = useStudio();
  const buttons = useRef<(HTMLButtonElement | null)[]>([]);
  return (
    <fieldset
      className={styles.samples}
      aria-label='Select a photo to edit'
    >
      {photos.map(({ file, title, position }, i) => (
        <button
          key={file}
          ref={(element) => {
            buttons.current[i] = element;
          }}
          type='button'
          aria-label={`Edit ${title}`}
          aria-pressed={editIndex === i}
          title={title}
          tabIndex={editIndex === i ? 0 : -1}
          onClick={() => setEditIndex(i)}
          onKeyDown={(event) => {
            if (event.key !== 'ArrowLeft' && event.key !== 'ArrowRight') return;
            event.preventDefault();
            const next =
              (i + (event.key === 'ArrowLeft' ? -1 : 1) + photos.length) %
              photos.length;
            setEditIndex(next);
            buttons.current[next]?.focus({ preventScroll: true });
          }}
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
              size={12}
              weight='fill'
              aria-hidden
            />
          )}
        </button>
      ))}
    </fieldset>
  );
}

export function AdjustDemo() {
  const { editIndex, edits, setEdit, filterFor, favorite, favorites } =
    useStudio();
  const photo = photos[editIndex];
  const edit = edits[editIndex];
  const preview = useRef<HTMLDivElement>(null);
  const [samples, setSamples] = useState<
    Record<number, Uint8ClampedArray | undefined>
  >({});
  const [comparing, setComparing] = useState(false);
  const [saving, setSaving] = useState(false);
  const [saveError, setSaveError] = useState('');
  const matrix = colorMatrix(comparing ? original : edit);
  const changed = filterFor(editIndex) !== 'none';
  const liked = favorites.includes(editIndex);

  async function save() {
    setSaving(true);
    setSaveError('');
    try {
      await saveJPEG(photo, edit);
    } catch {
      setSaveError(`Couldn’t save ${photo.title}. Try again.`);
    } finally {
      setSaving(false);
    }
  }

  useEffect(() => {
    const release = () => setComparing(false);
    const press = (event: KeyboardEvent) => {
      if (
        event.key.toLowerCase() !== 'm' ||
        event.repeat ||
        event.metaKey ||
        event.ctrlKey ||
        event.altKey ||
        event.defaultPrevented ||
        document.querySelector('[role="dialog"]') ||
        (event.target instanceof Element &&
          event.target.closest(
            'textarea, input:not([type="range"]), [contenteditable]',
          ))
      )
        return;
      const rect = preview.current?.getBoundingClientRect();
      if (rect && rect.bottom > 0 && rect.top < window.innerHeight)
        setComparing(true);
    };
    const lift = (event: KeyboardEvent) => {
      if (event.key.toLowerCase() === 'm') release();
    };
    window.addEventListener('keydown', press);
    window.addEventListener('keyup', lift);
    window.addEventListener('blur', release);
    return () => {
      window.removeEventListener('keydown', press);
      window.removeEventListener('keyup', lift);
      window.removeEventListener('blur', release);
    };
  }, []);

  return (
    <div className={styles.editor}>
      <div className={styles.toolbar}>
        <button
          type='button'
          className={styles.favorite}
          title={liked ? 'Remove from favorites' : 'Add to favorites'}
          aria-label={`Favorite ${photo.title}`}
          aria-pressed={liked}
          onClick={() => favorite(editIndex)}
        >
          <HeartIcon
            size={19}
            weight={liked ? 'fill' : 'regular'}
            aria-hidden
          />
        </button>
        <span aria-live='polite'>{photo.title}</span>
        <button
          type='button'
          className={styles.save}
          disabled={saving}
          onClick={save}
        >
          <DownloadSimpleIcon
            size={17}
            weight='bold'
            aria-hidden
          />
          {saving ? 'Saving…' : 'Save JPEG'}
        </button>
      </div>
      {saveError && (
        <p
          role='alert'
          className={styles.error}
        >
          {saveError}
        </p>
      )}
      <div className={styles.stage}>
        <div
          className={styles.preview}
          ref={preview}
        >
          <PhotoTransition
            index={editIndex}
            imageProps={(i) => ({
              src: `/photos/${photos[i].file}.webp`,
              alt: photos[i].alt,
              fill: true,
              sizes: '(max-width: 760px) 90vw, (max-width: 1350px) 62vw, 836px',
              draggable: false,
              style: { filter: comparing ? 'none' : filterFor(i) },
              onLoad: (event) => {
                if (samples[i]) return;
                const pixels = sample(event.currentTarget);
                setSamples((current) => ({ ...current, [i]: pixels }));
              },
            })}
          />
          <button
            type='button'
            className={styles.compare}
            disabled={!changed}
            aria-label='Hold to compare with original'
            aria-keyshortcuts='M'
            aria-pressed={comparing && changed}
            onPointerDown={(event) => {
              if (event.button !== 0) return;
              event.currentTarget.setPointerCapture(event.pointerId);
              setComparing(true);
            }}
            onPointerUp={() => setComparing(false)}
            onLostPointerCapture={() => setComparing(false)}
            onContextMenu={(event) => event.preventDefault()}
            onClick={(event) => {
              if (event.detail === 0) setComparing((current) => !current);
            }}
            onBlur={() => setComparing(false)}
          >
            <SquareHalfIcon
              size={18}
              weight='fill'
              aria-hidden
            />
            {!changed || comparing ? 'Original' : 'Hold to compare'}
            <kbd>M</kbd>
          </button>
        </div>
        <Samples />
      </div>
      <fieldset
        className={styles.inspector}
        aria-label='Photo adjustments'
      >
        <div className={styles.header}>
          <span>
            <SlidersHorizontalIcon
              size={20}
              aria-hidden
            />
            Adjust
          </span>
          <button
            type='button'
            disabled={!changed}
            onClick={() => {
              setComparing(false);
              setEdit(original);
            }}
          >
            <ArrowCounterClockwiseIcon
              size={15}
              aria-hidden
            />
            Reset
          </button>
        </div>
        <Histogram
          pixels={samples[editIndex]}
          matrix={matrix}
        />
        <div className={styles.sliders}>
          {controls.map(([name, limit]) => (
            <label
              key={name}
              className={styles.control}
            >
              {name}
              <span aria-hidden>
                {edit[name] > 0 && '+'}
                {edit[name].toFixed(2)}
              </span>
              <input
                className={styles[name]}
                type='range'
                min={-limit}
                max={limit}
                step='0.01'
                value={edit[name]}
                onChange={(event) =>
                  setEdit({
                    ...edit,
                    [name]: event.currentTarget.valueAsNumber,
                  })
                }
              />
            </label>
          ))}
        </div>
      </fieldset>
    </div>
  );
}
