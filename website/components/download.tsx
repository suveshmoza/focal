'use client';

import { DownloadSimpleIcon } from '@phosphor-icons/react/ssr';
import { Dialog } from 'radix-ui';

import { FirstLaunch } from './first-launch';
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
        description='System requirements and first-launch instructions for Focal.'
      >
        <p className='text-muted'>
          For Apple silicon and Intel Macs running macOS 14 Sonoma or later.
        </p>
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
        <ol className='marker:text-accent my-5 list-decimal space-y-3 pl-5'>
          <li>{disk ? 'Open the disk image.' : 'Unzip the download.'}</li>
          <li>
            Drag <strong>Focal</strong> into <strong>Applications</strong>
            {disk && ', then eject the disk'}.
          </li>
          <li>Open Focal from Applications.</li>
        </ol>
        <div className='border-line space-y-2 border-t pt-4 text-sm leading-relaxed'>
          <p className='font-semibold'>If macOS blocks the first launch</p>
          <p className='text-muted'>
            <FirstLaunch />
          </p>
        </div>
      </Modal>
    </Dialog.Root>
  );
}
