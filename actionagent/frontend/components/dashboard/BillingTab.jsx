import React from 'react';
import { useTheme } from '../../contexts/ThemeContext';

// Settings -> Billing. The engine has no billing of its own: what is shown
// here is what the host app reported through
// ActionAgent.subscription_resolver, and nothing is invented for a key it
// left out. With no subscription at all the tab is not offered.

export function hasSubscription(subscription) {
  return Boolean(subscription && typeof subscription.plan_name === 'string' && subscription.plan_name.trim());
}

// "2027-01-01" reads as "January 1, 2027"; anything else is the host's own
// wording and is shown as given.
export function formatBillingDate(value) {
  if (!value) return null;
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(value));
  if (!match) return String(value);
  const date = new Date(Date.UTC(Number(match[1]), Number(match[2]) - 1, Number(match[3])));
  return date.toLocaleDateString('en-US', { year: 'numeric', month: 'long', day: 'numeric', timeZone: 'UTC' });
}

export function planLabel(planName) {
  const name = String(planName || '').trim();
  return /\bplan$/i.test(name) ? name : `${name} Plan`;
}

function titleize(value) {
  const text = String(value || '').replace(/_/g, ' ').trim();
  return text ? text.charAt(0).toUpperCase() + text.slice(1) : '';
}

// What the line under the plan name says about the next billing date.
export function renewalLine(subscription) {
  const date = formatBillingDate(subscription.renews_on);
  if (!date) return null;
  return subscription.cancel_at_period_end ? `Ends on ${date}` : `Renews on ${date}`;
}

export default function BillingTab({ subscription, upgradeUrl = null }) {
  const { darkMode } = useTheme();
  if (!hasSubscription(subscription)) return null;

  const cardStyle = {
    backgroundColor: darkMode ? '#1f1f1f' : '#ffffff',
    borderColor: darkMode ? '#2a2a2a' : '#e5e7eb',
  };
  const strong = darkMode ? 'text-white' : 'text-gray-900';
  const muted = darkMode ? 'text-gray-400' : 'text-gray-500';
  const heading = `text-lg font-semibold mb-4 ${strong}`;
  const secondaryButton = `px-4 py-2 rounded-lg ${darkMode ? 'bg-gray-700 text-gray-300' : 'bg-gray-200 text-gray-700'}`;

  const { payment_method: paymentMethod, invoices, manage_url: manageUrl } = subscription;
  const details = [subscription.price, renewalLine(subscription)].filter(Boolean).join(' · ');
  const isEnterprise = subscription.plan_name.trim().toLowerCase() === 'enterprise';

  return (
    <div className="space-y-6" data-testid="billing-tab">
      <div className="border rounded-lg p-6" style={cardStyle}>
        <h3 className={heading}>Subscription</h3>
        <div className="flex items-center justify-between p-4 rounded-lg" style={{ backgroundColor: darkMode ? '#252525' : '#f9fafb' }}>
          <div>
            <p className={`font-medium ${strong}`} data-testid="billing-plan">
              {planLabel(subscription.plan_name)}
              {subscription.status && (
                <span className={`ml-2 text-xs font-normal ${muted}`} data-testid="billing-status">{titleize(subscription.status)}</span>
              )}
            </p>
            <p className={`text-sm ${muted}`} data-testid="billing-details">{details || 'Current plan'}</p>
          </div>
          <div className="flex items-center gap-2">
            {manageUrl && (
              <a href={manageUrl} className={secondaryButton} data-testid="billing-manage">Manage billing</a>
            )}
            {upgradeUrl && !isEnterprise && (
              <a href={upgradeUrl} className="px-4 py-2 bg-red-500 text-white rounded-lg hover:bg-red-600" data-testid="billing-upgrade">
                Change plan
              </a>
            )}
          </div>
        </div>
      </div>

      {paymentMethod && (
        <div className="border rounded-lg p-6" style={cardStyle} data-testid="billing-payment-method">
          <h3 className={heading}>Payment Method</h3>
          <p className={muted}>
            {[paymentMethod.brand, paymentMethod.last4 && `ending in ${paymentMethod.last4}`].filter(Boolean).join(' ')}
            {paymentMethod.expires && ` · expires ${paymentMethod.expires}`}
          </p>
        </div>
      )}

      {Array.isArray(invoices) && (
        <div className="border rounded-lg p-6" style={cardStyle} data-testid="billing-invoices">
          <h3 className={heading}>Invoices</h3>
          {invoices.length === 0 ? (
            <p className={muted}>No invoices yet</p>
          ) : (
            <ul className="divide-y" style={{ borderColor: cardStyle.borderColor }}>
              {invoices.map((invoice, index) => (
                <li key={invoice.id || index} className="flex items-center justify-between py-3 text-sm">
                  <span className={strong}>{formatBillingDate(invoice.date) || invoice.id || 'Invoice'}</span>
                  <span className={`flex items-center gap-4 ${muted}`}>
                    {invoice.amount && <span>{invoice.amount}</span>}
                    {invoice.status && <span>{titleize(invoice.status)}</span>}
                    {invoice.url && (
                      <a href={invoice.url} target="_blank" rel="noopener noreferrer" className="text-red-500 hover:underline">View</a>
                    )}
                  </span>
                </li>
              ))}
            </ul>
          )}
        </div>
      )}
    </div>
  );
}
