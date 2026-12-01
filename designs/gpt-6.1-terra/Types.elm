module Types exposing (..)


{-| A nonempty binary tree of choices in index order. -}
type Tree a
    = Leaf a
    | Branch (Tree a) (Tree a)


{-| The two unsigned 32-bit halves of an input number. -}
type alias Input =
    { high : Int -- The most significant 32 bits.
    , low : Int -- The least significant 32 bits.
    }


{-| A token spelling and its following choices. -}
type alias Token =
    { spelling : String -- The token's lowercase letters.
    , row : Row -- The choices that can follow this token.
    }


{-| The ordered choices that can follow a token. -}
type alias Row =
    { middles : Tree Int -- The 64 middle-token indexes in row order.
    , endings : Tree String -- The 32 ending spellings in row order.
    }


{-| The ordered beginnings and middle tokens used by the encoder. -}
type alias Model =
    { beginnings : Tree Token -- The 256 beginnings in index order.
    , middles : Tree Token -- The 512 middle tokens in index order.
    }
