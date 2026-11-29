-- The factory is a reason of its own for taking stock out (the owner,
-- 2026-11-29). Until now it was "other" with "مصنع" typed in; pieces sent to
-- the factory - to be fixed, altered, matched - are the most common
-- take-out that is expected back, and they are what "where the pieces are"
-- lists as away. Earlier take-outs typed as other stay as they were.
--
-- On its own in this file: a new enum value cannot be used in the same
-- transaction that adds it.

alter type public.stock_out_reason add value if not exists 'factory' before 'other';
