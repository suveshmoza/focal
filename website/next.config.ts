import type { NextConfig } from 'next';

const nextConfig: NextConfig = {
  // Use the same public origin for prerendered pages and on-demand crawler responses.
  env: { FOCAL_SITE_URL: process.env.FOCAL_SITE_URL },
  devIndicators: false,
  cacheComponents: true,
  partialPrefetching: true,
  turbopack: {
    rules: {
      '*.css': {
        loaders: ['@tailwindcss/turbopack'],
        as: '*.css',
      },
    },
  },
};

export default nextConfig;
