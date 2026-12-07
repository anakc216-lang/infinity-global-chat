-- Public, link-only game catalog.
-- Game files and cover images stay hosted by their original websites; this table stores links only.
-- Run this file in the Supabase SQL Editor before enabling public game sharing.

CREATE TABLE IF NOT EXISTS public.public_games (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  title TEXT NOT NULL CHECK (char_length(btrim(title)) BETWEEN 1 AND 120),
  game_url TEXT NOT NULL UNIQUE CHECK (
    char_length(game_url) <= 2000
    AND game_url ~* '^https://[^/@[:space:]?#]+(/[^[:space:]#]*)?([?#][^[:space:]]*)?$'
  ),
  thumbnail_url TEXT,
  username TEXT NOT NULL CHECK (char_length(btrim(username)) BETWEEN 1 AND 80),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.public_games
  ADD COLUMN IF NOT EXISTS thumbnail_url TEXT;

ALTER TABLE public.public_games
  ALTER COLUMN title SET DEFAULT 'Game';

ALTER TABLE public.public_games
  DROP CONSTRAINT IF EXISTS public_games_thumbnail_url_valid,
  ADD CONSTRAINT public_games_thumbnail_url_valid CHECK (
    thumbnail_url IS NULL OR (
      char_length(thumbnail_url) <= 2000
      AND thumbnail_url ~* '^https://[^/@[:space:]?#]+(/[^[:space:]#]*)?([?#][^[:space:]]*)?$'
    )
  );

CREATE INDEX IF NOT EXISTS idx_public_games_created
  ON public.public_games (created_at DESC, id DESC);

ALTER TABLE public.public_games ENABLE ROW LEVEL SECURITY;
GRANT USAGE ON SCHEMA public TO anon, authenticated;
REVOKE ALL ON TABLE public.public_games FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.public_games TO anon, authenticated;

DROP POLICY IF EXISTS "Public games are readable" ON public.public_games;
CREATE POLICY "Public games are readable"
  ON public.public_games FOR SELECT
  TO anon, authenticated
  USING (TRUE);

DROP FUNCTION IF EXISTS public.create_public_game(TEXT, TEXT, TEXT, BOOLEAN);

CREATE OR REPLACE FUNCTION public.create_public_game(
  p_username TEXT,
  p_title TEXT,
  p_game_url TEXT,
  p_thumbnail_url TEXT,
  p_rights_confirmed BOOLEAN
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_game public.public_games;
  v_catalog_count BIGINT;
  v_title TEXT;
  v_thumbnail_url TEXT;
BEGIN
  IF NULLIF(BTRIM(p_username), '') IS NULL
     OR char_length(BTRIM(p_username)) > 80
     OR (NULLIF(BTRIM(p_title), '') IS NOT NULL AND char_length(BTRIM(p_title)) > 120)
     OR p_game_url IS NULL
     OR char_length(BTRIM(p_game_url)) > 2000
     OR p_rights_confirmed IS DISTINCT FROM TRUE THEN
    RETURN jsonb_build_object('success', FALSE, 'error', 'Please check the HTTPS game link and sharing-rights confirmation.');
  END IF;

  IF BTRIM(p_game_url) !~* '^https://[^/@[:space:]?#]+(/[^[:space:]#]*)?([?#][^[:space:]]*)?$' THEN
    RETURN jsonb_build_object('success', FALSE, 'error', 'Use a valid external HTTPS game link.');
  END IF;

  v_thumbnail_url := NULLIF(BTRIM(p_thumbnail_url), '');
  IF v_thumbnail_url IS NOT NULL AND (
    char_length(v_thumbnail_url) > 2000
    OR v_thumbnail_url !~* '^https://[^/@[:space:]?#]+(/[^[:space:]#]*)?([?#][^[:space:]]*)?$'
  ) THEN
    RETURN jsonb_build_object('success', FALSE, 'error', 'Use a valid HTTPS cover image link or leave it blank.');
  END IF;

  v_title := LEFT(COALESCE(NULLIF(BTRIM(p_title), ''), 'Game'), 120);

  PERFORM pg_advisory_xact_lock(807314928);
  SELECT count(*) INTO v_catalog_count
  FROM public.public_games;
  IF v_catalog_count >= 10000 THEN
    RETURN jsonb_build_object('success', FALSE, 'error', 'The public games catalog is full (10,000 links).');
  END IF;

  INSERT INTO public.public_games (title, game_url, thumbnail_url, username)
  VALUES (v_title, BTRIM(p_game_url), v_thumbnail_url, LEFT(BTRIM(p_username), 80))
  RETURNING * INTO v_game;

  RETURN jsonb_build_object(
    'success', TRUE,
    'game', jsonb_build_object(
      'id', v_game.id,
      'title', v_game.title,
      'game_url', v_game.game_url,
      'thumbnail_url', v_game.thumbnail_url,
      'username', v_game.username,
      'created_at', v_game.created_at
    )
  );
EXCEPTION
  WHEN unique_violation THEN
    RETURN jsonb_build_object('success', FALSE, 'error', 'This game link has already been shared.');
END;
$$;

REVOKE ALL ON FUNCTION public.create_public_game(TEXT, TEXT, TEXT, TEXT, BOOLEAN) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_public_game(TEXT, TEXT, TEXT, TEXT, BOOLEAN) TO anon, authenticated;

DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE public.public_games;
EXCEPTION
  WHEN duplicate_object THEN NULL;
END;
$$;

NOTIFY pgrst, 'reload schema';
