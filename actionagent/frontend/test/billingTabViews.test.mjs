import assert from 'node:assert/strict';
import { mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import test, { after, before } from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';

// Settings -> Billing, bundled with esbuild and rendered to static markup:
// it shows the plan the host app reported and nothing it did not, and the
// tab is not offered at all without a subscription.

const root = fileURLToPath(new URL('..', import.meta.url));
const bundlePath = fileURLToPath(new URL(`../node_modules/.cache/billing-tab-${process.pid}.mjs`, import.meta.url));

let render, settingsTabs, hasSubscription, formatBillingDate, planLabel, renewalLine;

before(async () => {
  const { outputFiles } = await build({
    stdin: {
      contents: `
        import React from 'react';
        import { renderToStaticMarkup } from 'react-dom/server';
        import { ThemeProvider } from './contexts/ThemeContext.jsx';
        import BillingTab from './components/dashboard/BillingTab.jsx';
        export { hasSubscription, formatBillingDate, planLabel, renewalLine } from './components/dashboard/BillingTab.jsx';
        export { settingsTabs } from './components/dashboard/SettingsView.jsx';
        export const render = (props) =>
          renderToStaticMarkup(React.createElement(ThemeProvider, null, React.createElement(BillingTab, props)));
      `,
      resolveDir: root,
      loader: 'jsx',
    },
    bundle: true,
    write: false,
    format: 'esm',
    platform: 'node',
    external: ['react', 'react-dom', 'react-dom/server'],
    logLevel: 'error',
  });
  mkdirSync(dirname(bundlePath), { recursive: true });
  writeFileSync(bundlePath, outputFiles[0].text);
  ({ render, settingsTabs, hasSubscription, formatBillingDate, planLabel, renewalLine } = await import(pathToFileURL(bundlePath).href));
});

after(() => rmSync(bundlePath, { force: true }));

const enterprise = {
  plan_name: 'Enterprise',
  status: 'active',
  price: '$269/month',
  renews_on: '2027-01-10',
  cancel_at_period_end: false,
  manage_url: '/billing',
  payment_method: { brand: 'Visa', last4: '4242', expires: '04/2028' },
  invoices: [{ id: 'in_1', date: '2026-12-10', amount: '$269.00', status: 'paid', url: '/billing/invoices/in_1' }],
};

test('the Billing tab is offered only when there is a subscription', () => {
  const ids = (subscription) => settingsTabs(subscription).map((tab) => tab.id);
  assert.deepEqual(ids(null), ['profile', 'api-keys', 'integrations', 'notifications']);
  assert.deepEqual(ids({}), ['profile', 'api-keys', 'integrations', 'notifications']);
  assert.deepEqual(ids(enterprise), ['profile', 'api-keys', 'integrations', 'notifications', 'billing']);
});

test('a subscription needs a plan name', () => {
  assert.equal(hasSubscription(null), false);
  assert.equal(hasSubscription(undefined), false);
  assert.equal(hasSubscription({ plan_name: '  ' }), false);
  assert.equal(hasSubscription({ status: 'active' }), false);
  assert.equal(hasSubscription({ plan_name: 'Pro' }), true);
});

test('nothing renders without a subscription', () => {
  assert.equal(render({ subscription: null }), '');
});

test('the real plan, price and renewal date are shown', () => {
  const html = render({ subscription: enterprise });
  assert.match(html, /data-testid="billing-plan"[^>]*>Enterprise Plan</);
  assert.match(html, /data-testid="billing-status"[^>]*>Active</);
  assert.match(html, /data-testid="billing-details"[^>]*>\$269\/month · Renews on January 10, 2027</);
  assert.doesNotMatch(html, /Free Plan/);
});

test('the payment method and invoices the host reported are listed', () => {
  const html = render({ subscription: enterprise });
  assert.match(html, /Visa ending in 4242 · expires 04\/2028/);
  assert.match(html, /December 10, 2026/);
  assert.match(html, /\$269\.00/);
  assert.match(html, /Paid/);
  assert.match(html, /href="\/billing\/invoices\/in_1"/);
  assert.match(html, /href="\/billing"[^>]*data-testid="billing-manage"/);
});

test('sections the host said nothing about are left out, not filled with placeholders', () => {
  const html = render({ subscription: { plan_name: 'Pro' } });
  assert.match(html, /Pro Plan/);
  assert.match(html, /Current plan/);
  assert.doesNotMatch(html, /Payment Method/);
  assert.doesNotMatch(html, /Invoices/);
  assert.doesNotMatch(html, /No payment method on file/);
  assert.doesNotMatch(html, /billing-manage/);
  assert.doesNotMatch(html, /billing-upgrade/);
});

test('an empty invoice list says there are none yet', () => {
  assert.match(render({ subscription: { plan_name: 'Pro', invoices: [] } }), /No invoices yet/);
});

test('a plan change is offered through the upgrade URL, except on Enterprise', () => {
  assert.match(render({ subscription: { plan_name: 'Pro' }, upgradeUrl: '/pricing' }), /href="\/pricing"[^>]*data-testid="billing-upgrade"/);
  assert.doesNotMatch(render({ subscription: enterprise, upgradeUrl: '/pricing' }), /billing-upgrade/);
});

test('a subscription set to cancel says when it ends', () => {
  assert.equal(renewalLine({ renews_on: '2027-01-10', cancel_at_period_end: true }), 'Ends on January 10, 2027');
  assert.equal(renewalLine({ renews_on: '2027-01-10' }), 'Renews on January 10, 2027');
  assert.equal(renewalLine({}), null);
});

test('dates are formatted when ISO and passed through otherwise', () => {
  assert.equal(formatBillingDate('2027-01-01'), 'January 1, 2027');
  assert.equal(formatBillingDate('2026-12-31T23:59:59Z'), 'December 31, 2026');
  assert.equal(formatBillingDate('the 1st of each month'), 'the 1st of each month');
  assert.equal(formatBillingDate(null), null);
});

test('a plan name that already says Plan is not doubled', () => {
  assert.equal(planLabel('Enterprise'), 'Enterprise Plan');
  assert.equal(planLabel('Founder plan'), 'Founder plan');
});

test('the settings view no longer hardcodes a plan, payment method or invoices', () => {
  const source = readFileSync(new URL('../components/dashboard/SettingsView.jsx', import.meta.url), 'utf8');
  assert.doesNotMatch(source, /Free Plan|No payment method on file|No invoices yet|Upgrade to Pro/);
});
