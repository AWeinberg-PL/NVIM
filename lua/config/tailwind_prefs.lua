-- Work Tailwind preferences (pcln-web and Horizon), read by lua/config/tailwind.lua.

return {
  settings = {
    -- Class strings passed to these functions count as Tailwind classes (hover,
    -- completion, conflict warnings), e.g. the slots and variants inside Horizon's
    -- tv({ ... }) in *.variants.ts.
    classFunctions = { 'tv', 'cn', 'cx', 'clsx', 'twMerge' },
    experimental = {
      -- The strings in top-level objects named ...Variants or ...Slots
      -- (`export const fooAsVariants = {`, up to the `}` that closes it at the
      -- start of a line), which variants files build before handing them to tv().
      classRegex = {
        { [[(?:Variants|Slots)\b[^=\n]*=\s*\{([\s\S]*?)\n\}]], [==[["'`]([^"'`]*)["'`]]==] },
      },
    },
  },

  -- Keep bracketed px (w-[390px], bottom-[7px]) rather than rewriting them as
  -- Tailwind v4 fractional steps (w-97.5, bottom-1.75). Whole steps stay
  -- suggested (w-[16px] -> w-4: pcln-web's spacing is the 4px grid).
  hide_canonical = {
    '%-%d+%.%d+$',
  },
}
