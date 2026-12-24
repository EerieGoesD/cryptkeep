-- The Amazon Appstore is a till too.
alter table public.store_subscriptions
  drop constraint if exists store_subscriptions_source_check;

alter table public.store_subscriptions
  add constraint store_subscriptions_source_check check (
    source in ('app_store', 'google_play', 'microsoft_store', 'huawei', 'amazon', 'stripe')
  );
