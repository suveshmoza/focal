'use client';

import {
  createContext,
  type ReactNode,
  useCallback,
  useContext,
  useId,
  useState,
} from 'react';

import { photos } from './photos';

export const original = {
  Exposure: 0,
  Contrast: 0,
  Saturation: 0,
  Temperature: 0,
};

// The preview, histogram and JPEG all use this sRGB transform. Exposure is
// expressed in stops, and contrast pivots around middle gray.
export function colorMatrix(edit: typeof original) {
  const gain = 2 ** (edit.Exposure / 2.2) * (1 + edit.Contrast);
  const warmth = edit.Temperature * 0.24;
  return [1 + warmth, 1, 1 - warmth].map((temperature, channel) => [
    ...[0.2126, 0.7152, 0.0722].map(
      (weight, index) =>
        gain *
        temperature *
        ((index === channel ? 1 + edit.Saturation : 0) -
          edit.Saturation * weight),
    ),
    0,
    -edit.Contrast / 2,
  ]);
}

function useStudioState() {
  const id = useId();
  const [favorites, setFavorites] = useState<number[]>([]);
  const [editIndex, setEditIndex] = useState(0);
  const [edits, setEdits] = useState(() => photos.map(() => original));

  const favorite = useCallback((i: number) => {
    setFavorites((list) =>
      list.includes(i) ? list.filter((item) => item !== i) : [...list, i],
    );
  }, []);

  function setEdit(edit: typeof original) {
    setEdits((list) => list.with(editIndex, edit));
  }

  function filterFor(i: number) {
    return Object.values(edits[i]).some(Boolean)
      ? `url("#${id}-photo-${i}")`
      : 'none';
  }

  return {
    id,
    favorites,
    favorite,
    editIndex,
    setEditIndex,
    edits,
    setEdit,
    filterFor,
  };
}

const Studio = createContext<ReturnType<typeof useStudioState> | null>(null);

export function StudioProvider({ children }: { children: ReactNode }) {
  const studio = useStudioState();
  return (
    <Studio.Provider value={studio}>
      <svg
        className='absolute'
        width='0'
        height='0'
        aria-hidden
      >
        <defs>
          {studio.edits.map((edit, i) => (
            <filter
              key={photos[i].file}
              id={`${studio.id}-photo-${i}`}
              colorInterpolationFilters='sRGB'
            >
              <feColorMatrix
                values={colorMatrix(edit).flat().join(' ') + ' 0 0 0 1 0'}
              />
            </filter>
          ))}
        </defs>
      </svg>
      {children}
    </Studio.Provider>
  );
}

export function useStudio() {
  const studio = useContext(Studio);
  if (!studio) throw new Error('Wrap the Focal demos in StudioProvider.');
  return studio;
}
