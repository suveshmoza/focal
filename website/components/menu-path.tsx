import { CaretRightIcon } from '@phosphor-icons/react/ssr';

export function MenuPath({ steps }: { steps: string[] }) {
  return (
    <span className='menu-path'>
      {steps.map((step, i) => (
        <span key={step}>
          {i > 0 && (
            <>
              <span className='sr-only'> then </span>
              <CaretRightIcon
                aria-hidden
                weight='bold'
                size='0.8em'
              />
            </>
          )}
          {step}
        </span>
      ))}
    </span>
  );
}
