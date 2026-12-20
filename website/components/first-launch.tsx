import Image from 'next/image';

export function FirstLaunch() {
  return (
    <>
      Focal is signed locally and hasn’t been notarized by Apple. If macOS says
      it can’t verify Focal, dismiss the alert and go to{' '}
      <strong>System Settings → Privacy &amp; Security</strong>. Scroll to
      Security, click <strong>Open Anyway</strong> next to Focal, then confirm
      with <strong>Open</strong>.
      <a
        className='my-3 block max-w-sm cursor-zoom-in'
        href='/open-anyway.png'
        target='_blank'
        rel='noreferrer'
        aria-label='Enlarge the Privacy & Security example in a new tab'
      >
        <Image
          src='/open-anyway.png'
          width={1430}
          height={1226}
          unoptimized
          className='h-auto w-full'
          alt='Apple’s example of the Open Anyway button in the Security section of Privacy & Security.'
        />
      </a>
      <a
        className='text-accent font-medium underline underline-offset-4'
        href='https://support.apple.com/en-in/102445'
        target='_blank'
        rel='noreferrer'
      >
        Read the guide on Apple Support
      </a>
    </>
  );
}
