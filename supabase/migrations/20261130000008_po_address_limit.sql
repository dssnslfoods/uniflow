-- The PO's delivery address is copied to its delivery notes, so it has the same limit (20261130000007).
alter table app.sales_orders
  add constraint sales_orders_address_length check (length(delivery_info ->> 'address') <= 1000);
