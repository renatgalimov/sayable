module Types exposing (..)


{-| A full binary tree holding 2^depth entries; a bit-index walks it, so every lookup finds an entry.
-}
type Table a
    = Leaf a -- one entry
    | Node (Table a) (Table a) -- entries whose next index bit is 0, then those whose bit is 1


{-| A beginning or middle token: its text and the context row that follows it.
-}
type alias Token =
    { spelling : String -- the letters this token adds to the word
    , row : Row -- the context row used for the next middle or ending
    }


{-| One context row: what may come after a given token.
-}
type alias Row =
    { middles : Table Int -- 64 middle IDs (0..511, index into Model.middles), in row order
    , endings : Table String -- 32 ending spellings, in row order
    }


{-| The loaded model, ready for encoding.
-}
type alias Model =
    { beginnings : Table Token -- the 256 beginnings, each with its own row (rows 0..255)
    , middles : Table Token -- the 512 middles by ID, each with its own row (rows 256..767)
    }


{-| The 64-bit input as two unsigned 32-bit halves; also the not-yet-read bit stream.
-}
type alias Bits =
    { high : Int -- bits 32..63
    , low : Int -- bits 0..31
    }
