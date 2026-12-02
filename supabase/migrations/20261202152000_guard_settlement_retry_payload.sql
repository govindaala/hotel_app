-- Prevent a reused (store_code, bill_no) key from being treated as a
-- successful retry when the invoice or any line item has changed.
-- This is a draft migration on a feature branch; do not apply to production
-- until the local Supabase test and schema review pass.

CREATE OR REPLACE FUNCTION public.settle_hotel_order(
  p_invoice jsonb,
  p_items jsonb,
  p_source text,
  p_partner_name text,
  p_partner_id text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public, pg_temp
AS $function$
DECLARE
  v_store_code text;
  v_bill_no text;
  v_table_no integer;
  v_invoice_id uuid;
  v_item_count integer;
  v_amount numeric;
  v_payment_mode text;
  v_existing_invoice public.invoices%ROWTYPE;
  v_expected_items jsonb;
  v_existing_items jsonb;
BEGIN
  IF jsonb_typeof(p_invoice) <> 'object' THEN
    RAISE EXCEPTION 'Invoice payload must be a JSON object';
  END IF;
  IF jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Invoice must contain at least one item';
  END IF;

  v_store_code := NULLIF(btrim(p_invoice->>'store_code'), '');
  v_bill_no := NULLIF(btrim(p_invoice->>'bill_no'), '');
  v_table_no := (p_invoice->>'table_no')::integer;
  v_payment_mode := upper(p_invoice->>'payment_mode');
  v_amount := (p_invoice->>'final_amount')::numeric;

  IF v_store_code IS NULL OR v_bill_no IS NULL OR v_table_no IS NULL THEN
    RAISE EXCEPTION 'Store, bill number, and table number are required';
  END IF;
  IF v_payment_mode NOT IN ('CASH', 'UPI') THEN
    RAISE EXCEPTION 'Unsupported payment mode: %', v_payment_mode;
  END IF;
  IF v_amount < 0 THEN
    RAISE EXCEPTION 'Invoice amount cannot be negative';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM jsonb_array_elements(p_items) AS elements(item)
    WHERE COALESCE((item->>'qty')::integer, 0) <= 0
       OR COALESCE((item->>'price')::numeric, -1) < 0
  ) THEN
    RAISE EXCEPTION 'Invoice item quantity or price is invalid';
  END IF;

  -- Canonical, order-independent representation of the exact line items
  -- written below. Duplicate identical lines remain duplicated in this array.
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'item_id', NULLIF(item->>'item_id', ''),
        'item_name', COALESCE(item->>'item_name', ''),
        'category', COALESCE(item->>'category', 'General'),
        'price', COALESCE((item->>'price')::numeric, 0),
        'qty', (item->>'qty')::integer,
        'total_price', COALESCE((item->>'total_price')::numeric, 0)
      )
      ORDER BY
        COALESCE(NULLIF(item->>'item_id', ''), ''),
        COALESCE(item->>'item_name', ''),
        COALESCE(item->>'category', 'General'),
        COALESCE((item->>'price')::numeric, 0),
        (item->>'qty')::integer,
        COALESCE((item->>'total_price')::numeric, 0)
    ),
    '[]'::jsonb
  )
  INTO v_expected_items
  FROM jsonb_array_elements(p_items) AS elements(item);

  INSERT INTO public.invoices (
    store_code, bill_no, table_no, waiter_id, cashier_partner_id,
    cashier_partner_name, subtotal, discount_pct, discount_amt,
    final_amount, payment_mode, created_at, customer_name, customer_phone
  )
  VALUES (
    v_store_code, v_bill_no, v_table_no,
    NULLIF(p_invoice->>'waiter_id', ''),
    NULLIF(p_invoice->>'cashier_partner_id', ''),
    NULLIF(p_invoice->>'cashier_partner_name', ''),
    COALESCE((p_invoice->>'subtotal')::numeric, 0),
    COALESCE((p_invoice->>'discount_pct')::numeric, 0),
    COALESCE((p_invoice->>'discount_amt')::numeric, 0),
    v_amount, v_payment_mode,
    COALESCE((p_invoice->>'created_at')::timestamptz, now()),
    NULLIF(btrim(p_invoice->>'customer_name'), ''),
    NULLIF(regexp_replace(COALESCE(p_invoice->>'customer_phone', ''), '[^0-9]', '', 'g'), '')
  )
  ON CONFLICT (store_code, bill_no) DO NOTHING
  RETURNING id INTO v_invoice_id;

  IF v_invoice_id IS NULL THEN
    SELECT *
      INTO v_existing_invoice
      FROM public.invoices
     WHERE store_code = v_store_code
       AND bill_no = v_bill_no
     FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Bill number conflict could not be resolved; manual reconciliation required';
    END IF;

    -- created_at is intentionally not part of the retry identity: the current
    -- client can generate a fresh timestamp for the same bill-number retry.
    IF v_existing_invoice.table_no IS DISTINCT FROM v_table_no
       OR v_existing_invoice.waiter_id::text IS DISTINCT FROM NULLIF(p_invoice->>'waiter_id', '')
       OR v_existing_invoice.cashier_partner_id::text IS DISTINCT FROM NULLIF(p_invoice->>'cashier_partner_id', '')
       OR v_existing_invoice.cashier_partner_name IS DISTINCT FROM NULLIF(p_invoice->>'cashier_partner_name', '')
       OR v_existing_invoice.subtotal IS DISTINCT FROM COALESCE((p_invoice->>'subtotal')::numeric, 0)
       OR v_existing_invoice.discount_pct IS DISTINCT FROM COALESCE((p_invoice->>'discount_pct')::numeric, 0)
       OR v_existing_invoice.discount_amt IS DISTINCT FROM COALESCE((p_invoice->>'discount_amt')::numeric, 0)
       OR v_existing_invoice.final_amount IS DISTINCT FROM v_amount
       OR upper(v_existing_invoice.payment_mode) IS DISTINCT FROM v_payment_mode
       OR v_existing_invoice.customer_name IS DISTINCT FROM NULLIF(btrim(p_invoice->>'customer_name'), '')
       OR v_existing_invoice.customer_phone IS DISTINCT FROM NULLIF(
         regexp_replace(COALESCE(p_invoice->>'customer_phone', ''), '[^0-9]', '', 'g'),
         ''
       )
    THEN
      RAISE EXCEPTION 'Bill number already exists with a different payload; manual reconciliation required';
    END IF;

    SELECT count(*)
      INTO v_item_count
      FROM public.invoice_items
     WHERE invoice_id = v_existing_invoice.id;

    IF v_item_count = 0 THEN
      RAISE EXCEPTION 'Bill number already exists without invoice items; manual reconciliation required';
    END IF;

    SELECT COALESCE(
      jsonb_agg(
        jsonb_build_object(
          'item_id', item_id::text,
          'item_name', COALESCE(item_name, ''),
          'category', COALESCE(category, 'General'),
          'price', COALESCE(price, 0),
          'qty', qty::integer,
          'total_price', COALESCE(total_price, 0)
        )
        ORDER BY
          COALESCE(item_id::text, ''),
          COALESCE(item_name, ''),
          COALESCE(category, 'General'),
          COALESCE(price, 0),
          qty::integer,
          COALESCE(total_price, 0)
      ),
      '[]'::jsonb
    )
    INTO v_existing_items
    FROM public.invoice_items
    WHERE invoice_id = v_existing_invoice.id;

    IF v_existing_items IS DISTINCT FROM v_expected_items THEN
      RAISE EXCEPTION 'Bill number already exists with a different payload; manual reconciliation required';
    END IF;

    RETURN jsonb_build_object(
      'invoice_id', v_existing_invoice.id,
      'already_settled', true
    );
  END IF;

  INSERT INTO public.invoice_items (
    invoice_id, item_id, item_name, category, price, qty, total_price
  )
  SELECT
    v_invoice_id,
    NULLIF(item->>'item_id', ''),
    COALESCE(item->>'item_name', ''),
    COALESCE(item->>'category', 'General'),
    COALESCE((item->>'price')::numeric, 0),
    (item->>'qty')::integer,
    COALESCE((item->>'total_price')::numeric, 0)
  FROM jsonb_array_elements(p_items) AS elements(item);

  UPDATE public.hotel_kots
  SET status = 'settled'
  WHERE store_code = v_store_code
    AND table_no = v_table_no
    AND status IS DISTINCT FROM 'settled';

  INSERT INTO public.daily_expenses (
    restaurant_id, store_code, title, amount, type, created_at, created_by_partner
  )
  VALUES (
    v_store_code,
    v_store_code,
    COALESCE(p_source, 'Hotel Sale') || ' Sale (' || v_payment_mode ||
      ') [प्रभारी: ' || COALESCE(p_partner_name, '') || ']',
    v_amount,
    'CASH_IN',
    COALESCE((p_invoice->>'created_at')::timestamptz, now()),
    NULLIF(p_partner_id, '')
  );

  RETURN jsonb_build_object('invoice_id', v_invoice_id, 'already_settled', false);
END;
$function$;

GRANT EXECUTE ON FUNCTION public.settle_hotel_order(jsonb, jsonb, text, text, text)
  TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
