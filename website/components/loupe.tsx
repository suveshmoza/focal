'use client';

import {
  MagnifyingGlassMinusIcon,
  MagnifyingGlassPlusIcon,
} from '@phosphor-icons/react/ssr';
import Image from 'next/image';
import { type ReactNode, useRef, useState } from 'react';

import styles from './loupe.module.css';

// Both layers use the same content box and object-fit. Keeping the glass and
// the scaled image on opposite translations holds the focal point still.
export function Loupe({
  src,
  filter = 'none',
  children,
  onZoom,
  magnified,
}: {
  src: string;
  filter?: string;
  children: ReactNode;
  magnified?: boolean;
  onZoom?: (on: boolean) => void;
}) {
  const [localZoom, setLocalZoom] = useState(false);
  const zoom = magnified ?? localZoom;
  const lens = useRef<HTMLSpanElement>(null);
  const drag = useRef<{ x: number; y: number } | null>(null);
  const point = useRef({ x: 0.5, y: 0.5 });
  function place(x: number, y: number) {
    const el = lens.current;
    if (!el) return;
    // The full-screen viewer letterboxes photos. Keep the lens over the
    // image when someone taps the zoom icon or drags into the margins.
    const img = el.parentElement?.querySelector('img');
    const aspect =
      img?.naturalWidth && img.naturalHeight
        ? img.naturalWidth / img.naturalHeight
        : el.clientWidth / el.clientHeight;
    const scale = (aspect * el.clientHeight) / el.clientWidth;
    const padX = Math.max(0, (1 - scale) / 2);
    const padY = Math.max(0, (1 - 1 / scale) / 2);
    if (!zoom && (x < padX || x > 1 - padX || y < padY || y > 1 - padY)) {
      x = y = 0.5;
    }
    point.current = {
      x: Math.max(padX, Math.min(1 - padX, x)),
      y: Math.max(padY, Math.min(1 - padY, y)),
    };
    el.style.setProperty('--x', point.current.x * 100 + '%');
    el.style.setProperty('--y', point.current.y * 100 + '%');
  }
  function move(
    event:
      | React.PointerEvent<HTMLButtonElement>
      | React.MouseEvent<HTMLButtonElement>,
  ) {
    const rect = event.currentTarget.getBoundingClientRect();
    place(
      (event.clientX - rect.left) / rect.width,
      (event.clientY - rect.top) / rect.height,
    );
  }
  function toggle(on: boolean) {
    if (magnified === undefined) setLocalZoom(on);
    onZoom?.(on);
  }

  return (
    <button
      type='button'
      className={styles.area}
      title={zoom ? 'Move to inspect, click to zoom out' : 'Click to magnify'}
      aria-label={zoom ? 'Close magnifier' : 'Magnify image'}
      aria-pressed={zoom}
      onPointerDown={(e) => {
        drag.current = { x: e.clientX, y: e.clientY };
        if (zoom) {
          e.currentTarget.setPointerCapture(e.pointerId);
          move(e);
        }
      }}
      onPointerMove={(e) => {
        if (zoom) move(e);
      }}
      onClick={(e) => {
        const down = drag.current;
        if (
          e.detail &&
          down &&
          Math.hypot(e.clientX - down.x, e.clientY - down.y) > 8
        )
          return;
        if (!zoom) {
          if (
            e.detail &&
            !(
              e.target instanceof Element &&
              e.target.closest('[data-zoom-hint]')
            )
          )
            move(e);
          else place(0.5, 0.5);
        }
        toggle(!zoom);
      }}
      onKeyDown={(e) => {
        if (!zoom || !e.key.startsWith('Arrow')) return;
        e.stopPropagation();
        e.preventDefault();
        const { x, y } = point.current;
        const step = e.shiftKey ? 0.15 : 0.04;
        place(
          x +
            (e.key === 'ArrowLeft' ? -step : e.key === 'ArrowRight' ? step : 0),
          y + (e.key === 'ArrowUp' ? -step : e.key === 'ArrowDown' ? step : 0),
        );
      }}
    >
      {children}
      <span
        ref={lens}
        className={styles.lens}
        aria-hidden
      >
        {zoom && (
          <>
            <span className={styles.glass}>
              <Image
                fill
                src={src}
                alt=''
                draggable={false}
                unoptimized
                loading='eager'
                style={{ filter }}
              />
            </span>
            <span className={styles.ring}>
              <span>2×</span>
            </span>
          </>
        )}
      </span>
      <span
        className={styles.hint}
        data-zoom-hint
      >
        {zoom ? (
          <MagnifyingGlassMinusIcon size={20} />
        ) : (
          <MagnifyingGlassPlusIcon size={20} />
        )}
      </span>
    </button>
  );
}
