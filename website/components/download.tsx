'use client';

import { DownloadSimpleIcon } from '@phosphor-icons/react/ssr';
import { Dialog } from 'radix-ui';

import { Button } from './ui/button';
import { Modal } from './ui/modal';

export function Download({ url }: { url: string }) {
  const disk = /\.dmg(?:$|[?#])/i.test(url);
  return (
    <Dialog.Root>
      <Dialog.Trigger asChild>
        <Button size='action'>
          <DownloadSimpleIcon
            size={19}
            weight='bold'
            aria-hidden
          />
          Download for Mac
        </Button>
      </Dialog.Trigger>
      <Modal
        title='Install Focal on your Mac'
        description='System requirements and first-launch instructions for the Focal preview.'
      >
        <p className='text-muted'>
          For Apple silicon and Intel Macs running macOS 14 Sonoma or later.
        </p>
        <ol className='marker:text-accent my-5 list-decimal space-y-3 pl-5'>
          <li>
            {disk
              ? 'Download and open the disk image.'
              : 'Download and unzip the preview.'}
          </li>
          <li>
            Drag <strong>Focal</strong> into <strong>Applications</strong>
            {disk && ', then eject the disk'}.
          </li>
          <li>
            Open Focal from Applications and choose the folders you want to
            browse.
          </li>
        </ol>
        <div className='border-line space-y-2 border-t pt-4 text-sm leading-relaxed'>
          <p className='font-semibold'>If macOS blocks the first launch</p>
          <p className='text-muted'>
            This preview is signed locally and hasn’t been notarized by Apple.
            Only open it if you trust the source.
          </p>
          <a
            className='text-accent inline-block font-medium underline underline-offset-4'
            href='https://support.apple.com/en-us/102445'
          >
            Apple’s first-launch guide
          </a>
        </div>
        <Button
          asChild
          className='mt-6 w-full'
        >
          <a
            href={url}
            download
          >
            <DownloadSimpleIcon
              aria-hidden
              weight='bold'
              size={19}
            />
            Download Focal {disk ? 'DMG' : 'ZIP'}
          </a>
        </Button>
      </Modal>
    </Dialog.Root>
  );
}
