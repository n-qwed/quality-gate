function required(name) {
  const value = process.env[name];
  if (!value) throw new Error(`${name} must be set`);
  return value;
}

export const config = {
  port: Number(process.env.PORT || 3000),
  databaseUrl: required('DATABASE_URL'),
  sessionSecret: required('SESSION_SECRET'),
  mailApiUrl: required('MAIL_API_URL'),
  mailApiKey: required('MAIL_API_KEY'),
  mailFrom: process.env.MAIL_FROM || 'orders@example.com',
  publicBaseUrl: process.env.PUBLIC_BASE_URL || 'https://orders.example.com',
  supportInbox: process.env.SUPPORT_INBOX || 'support@example.com',
  paymentsApiUrl: required('PAYMENTS_API_URL'),
  paymentsApiKey: required('PAYMENTS_API_KEY'),
  paymentsWebhookSecret: required('PAYMENTS_WEBHOOK_SECRET'),
  carrierApiUrl: required('CARRIER_API_URL'),
  carrierApiKey: required('CARRIER_API_KEY'),
};
