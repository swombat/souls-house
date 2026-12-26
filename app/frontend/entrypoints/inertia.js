import { createInertiaApp } from '@inertiajs/svelte';
import { router } from '@inertiajs/core';
import { mount } from 'svelte';
import Layout from '../layouts/Layout.svelte';
import PageUnavailable from '$lib/components/misc/PageUnavailable.svelte';
import * as logging from '$lib/logging';
import { createPageLoader } from '$lib/page-loader';

// Configure CSRF token for all Inertia requests
// This is the correct way to handle CSRF tokens with Inertia.js and Rails
router.defaults = {
  headers: {
    'X-CSRF-Token': () => {
      const token = document.querySelector('meta[name="csrf-token"]')?.getAttribute('content');
      return token || '';
    },
  },
};

// One file per page: a visitor downloads the page they open, not all of them.
const loadPage = createPageLoader(import.meta.glob('../pages/**/*.svelte'), {
  unavailable: { default: PageUnavailable },
});

createInertiaApp({
  // Set default page title
  // see https://inertia-rails.dev/guide/title-and-meta
  //
  // title: title => title ? `${title} - App` : 'App',

  // Disable progress bar
  //
  // see https://inertia-rails.dev/guide/progress-indicators
  // progress: false,

  resolve: async (name) => {
    const page = await loadPage(name);

    // To use a default layout, import the Layout component
    // and use the following line.
    // see https://inertia-rails.dev/guide/pages#default-layouts
    //
    return { default: page.default, layout: page.layout || Layout };
  },

  setup({ el, App, props }) {
    if (el) {
      mount(App, { target: el, props });
      // The page in plain HTML (layouts/_plain_page) is for readers that don't
      // run JavaScript. It goes only once the page has mounted: if the bundle
      // fails, or mount throws, the text stays instead of a blank page.
      document.getElementById('plain-page')?.remove();
    } else {
      logging.error(
        'Missing root element.\n\n' +
          'If you see this error, it probably means you load Inertia.js on non-Inertia pages.\n' +
          'Consider moving <%= vite_javascript_tag "inertia" %> to the Inertia-specific layout instead.'
      );
    }
  },
});
