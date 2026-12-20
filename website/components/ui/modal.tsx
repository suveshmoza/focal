'use client';

import { XIcon } from '@phosphor-icons/react/ssr';
import { Dialog } from 'radix-ui';
import type { ReactNode } from 'react';

import { cn } from '@/lib/utils';

import { Button } from './button';

export function Modal({
  title,
  description,
  children,
  wide = false,
  onStep,
}: {
  title: string;
  description: string;
  children: ReactNode;
  wide?: boolean;
  onStep?: (direction: number) => void;
}) {
  return (
    <Dialog.Portal>
      <Dialog.Overlay className='modal-overlay fixed inset-0' />
      <Dialog.Content
        className={cn(
          'modal-panel fixed overflow-auto rounded-3xl bg-surface p-6 sm:p-8',
          wide && 'modal-wide',
        )}
        onKeyDown={(event) => {
          if (!onStep || event.altKey || event.metaKey || event.ctrlKey) return;
          if (event.key === 'ArrowRight' || event.key === 'ArrowLeft') {
            event.preventDefault();
            onStep(event.key === 'ArrowRight' ? 1 : -1);
          }
        }}
      >
        <div className='bg-surface sticky -top-6 z-10 -mx-1 mb-2 flex items-center justify-between gap-3 py-2 sm:-top-8'>
          <Dialog.Title className='text-2xl font-semibold tracking-tight'>
            {title}
          </Dialog.Title>
          <Dialog.Close asChild>
            <Button
              aria-label='Close'
              size='icon'
              variant='ghost'
              className='-mr-2'
            >
              <XIcon size={22} />
            </Button>
          </Dialog.Close>
        </div>
        <Dialog.Description className='sr-only'>
          {description}
        </Dialog.Description>
        {children}
      </Dialog.Content>
    </Dialog.Portal>
  );
}
