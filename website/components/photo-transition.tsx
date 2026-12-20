'use client';

import { AnimatePresence, motion, useReducedMotion } from 'motion/react';
import Image, { type ImageProps } from 'next/image';
import { type ReactNode, useEffect, useRef, useState } from 'react';

export function PhotoTransition({
  index,
  imageProps,
  wrapImage,
  duration = 0.14,
}: {
  index: number;
  imageProps: (index: number) => ImageProps;
  wrapImage?: (index: number, image: ReactNode) => ReactNode;
  duration?: number;
}) {
  const reduced = useReducedMotion();
  const [ready, setReady] = useState(index);
  const images = useRef<(HTMLImageElement | null)[]>([]);

  // An exiting layer can be selected again without firing another load event.
  useEffect(() => {
    const image = images.current[index];
    if (!image || index === ready) return;
    let cancelled = false;
    const show = () => {
      if (!cancelled) setReady(index);
    };
    image.decode().then(show, show);
    return () => {
      cancelled = true;
    };
  }, [index, ready]);

  // Decode underneath the current photo. Only the top layer fades, so
  // the background never shows through between two opaque photographs.
  const layers = ready === index ? [index] : [index, ready];

  return (
    <AnimatePresence initial={false}>
      {layers.map((layer) => {
        const { alt, src, ...props } = imageProps(layer);
        const image = (
          <Image
            alt={alt}
            src={src}
            {...props}
            ref={(element) => {
              images.current[layer] = element;
            }}
          />
        );
        return (
          <motion.span
            key={layer}
            className='absolute inset-0'
            aria-hidden={layer !== index}
            initial={false}
            style={{ visibility: layer === ready ? 'visible' : 'hidden' }}
            animate={{ opacity: 1 }}
            transition={{ duration: 0 }}
            exit={{
              opacity: 0,
              transition: {
                duration: reduced ? 0 : duration,
                ease: 'easeInOut',
              },
            }}
          >
            {wrapImage ? wrapImage(layer, image) : image}
          </motion.span>
        );
      })}
    </AnimatePresence>
  );
}
