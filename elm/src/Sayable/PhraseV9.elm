module Sayable.PhraseV9 exposing (DecodeError(..), EncodeError(..), Model, ModelError, UInt64, decode, encode, fromWords, loadModel, toWords)

import Array exposing (Array)
import Bitwise
import Dict exposing (Dict)
import Bytes exposing (Bytes)
import Result exposing (andThen, fromMaybe)
import Sayable.PhraseV9.Bits as Bits
import Sayable.PhraseV9.Model as ModelLoader


type Model
    = Model Tables


type alias ModelError =
    ModelLoader.ModelError


type UInt64
    = UInt64 { high : Int, low : Int }


type EncodeError
    = RenderError String


type DecodeError
    = InvalidPhrase String


type alias Tables =
    ModelLoader.Tables


type WordShape
    = Short
    | Medium
    | Long


type LayoutChoices choice
    = LayoutChoices choice choice choice choice


type MiddleWidth
    = FourBits
    | FiveBits
    | SixBits


type PhraseLength
    = ThreeWords
    | FourWords


type MiddlePosition
    = FirstMiddle
    | LaterMiddle


type WordPlan
    = ShortWord
    | MediumWord MiddleWidth
    | LongWord MiddleWidth MiddleWidth


type alias PhraseRenderState =
    { layout : List WordPlan
    , remainingBits : Bits.Buffer
    , wordsReversed : List String
    }


type SuffixPlan
    = EndBeginning ModelLoader.Beginning
    | FirstOfOne ModelLoader.Beginning MiddleWidth
    | FirstOfTwo ModelLoader.Beginning MiddleWidth MiddleWidth
    | EndMiddle ModelLoader.Middle
    | SecondOfTwo ModelLoader.Middle MiddleWidth
    | EndLast ModelLoader.Last


type alias SuffixRenderState =
    { plan : SuffixPlan
    , prefix : String
    , remainingBits : Bits.Buffer
    }


type alias RenderedWord =
    { word : String
    , remainingBits : Bits.Buffer
    }


type alias SuffixParseState =
    { previousToken : Int
    , remainingText : String
    , middlesRemaining : Int
    , digitsReversed : List Int
    }


type alias TokenMatch =
    { digit : Int
    , tokenIndex : Int
    , remainingText : String
    }


type alias PhrasePackingState =
    { wordIndex : Int
    , wordDigits : List (List Int)
    , remainingWidths : List Int
    , bits : Bits.Buffer
    }


{-| Loads and validates the model tables from their binary representation. -}
loadModel : Bytes -> Result ModelError Model
loadModel bytes =
    ModelLoader.load bytes |> Result.map Model


{-| Constructs a UInt64 from its unsigned high and low 32-bit words or reports an out-of-range word. -}
fromWords : { high : Int, low : Int } -> Result String UInt64
fromWords words =
    if words.high < 0 || words.high > 0xFFFFFFFF then
        Err ("high word is outside 0..4294967295: " ++ String.fromInt words.high)

    else if words.low < 0 || words.low > 0xFFFFFFFF then
        Err ("low word is outside 0..4294967295: " ++ String.fromInt words.low)

    else
        Ok (UInt64 words)


{-| Returns the unsigned high and low 32-bit words of a UInt64. -}
toWords : UInt64 -> { high : Int, low : Int }
toWords (UInt64 words) =
    words


{-| Encodes an unsigned 64-bit integer as a phrase, or reports a rendering error. -}
encode : Model -> UInt64 -> Result EncodeError String
encode (Model tables) (UInt64 words) =
    renderBits tables (Bits.fromWords words) |> Result.mapError RenderError


{-| Reads the low four bits to select a layout and renders the remaining bits as words. -}
renderBits : Tables -> Bits.Buffer -> Result String String
renderBits tables bits =
    Bits.read 4 bits
        |> Result.map
            (\{ value, remainingBits } ->
                let
                    layout =
                        selectLayout value
                in
                { layout = planWords (if List.length layout == 3 then ThreeWords else FourWords) FirstMiddle layout
                , remainingBits = remainingBits
                , wordsReversed = []
                }
            )
        |> andThen (renderWords tables)


{-| Decodes a three- or four-word phrase to an unsigned 64-bit integer, rejecting invalid phrases. -}
decode : Model -> String -> Result DecodeError UInt64
decode (Model tables) phrase =
    splitPhrase phrase
        |> andThen (parseWords (ModelLoader.decoding tables))
        |> andThen decodeWordDigits


{-| Splits on literal spaces, rejecting phrases over 27 characters or outside three to four words. -}
splitPhrase : String -> Result DecodeError (List String)
splitPhrase phrase =
    if String.length phrase > 27 then
        Err (InvalidPhrase ("too long: " ++ String.fromInt (String.length phrase)))

    else
        let
            words =
                String.split " " phrase
        in
        if List.length words > 4 then
            Err (InvalidPhrase ("too many words: " ++ String.fromInt (List.length words)))

        else if List.length words < 3 then
            Err (InvalidPhrase ("too few words: " ++ String.fromInt (List.length words)))

        else
            Ok words


{-| Parses each word into token digits, reporting an invalid word if parsing fails. -}
parseWords : ModelLoader.DecodingTables -> List String -> Result DecodeError (List (List Int))
parseWords tables words =
    List.foldr
        (\word parsed ->
            Result.map2 (::)
                (parseWord tables word |> fromMaybe (InvalidPhrase ("invalid word: " ++ word)))
                parsed
        )
        (Ok [])
        words


{-| Finds the token-count layout and packs its index and word digits into an unsigned 64-bit integer. -}
decodeWordDigits : List (List Int) -> Result DecodeError UInt64
decodeWordDigits wordDigits =
    let
        layout =
            List.map List.length wordDigits
    in
    indexedLayoutLengths
        |> List.filter (\( _, lengths ) -> lengths == layout)
        |> List.head
        |> fromMaybe (InvalidPhrase ("invalid word layout: " ++ String.join "," (List.map String.fromInt layout)))
        |> andThen
            (\( layoutIndex, _ ) ->
                Bits.write { width = 4, value = layoutIndex } Bits.empty
                    |> Result.mapError InvalidPhrase
            )
        |> andThen
            (\bits ->
                packWords
                    { wordIndex = 0
                    , wordDigits = wordDigits
                    , remainingWidths = middleWidths layout
                    , bits = bits
                    }
                    |> Result.mapError InvalidPhrase
            )
        |> Result.map (Bits.toWords >> UInt64)


{-| Returns the number of tokens in a short, medium, or long word. -}
shapeLength : WordShape -> Int
shapeLength shape =
    case shape of
        Short ->
            2

        Medium ->
            3

        Long ->
            4


{-| Stores all 16 phrase-v9 layouts in wire order, grouped by the high two selector bits. -}
shapeLayouts : LayoutChoices (LayoutChoices (List WordShape))
shapeLayouts =
    LayoutChoices
        (LayoutChoices
            [ Short, Short, Short, Long ]
            [ Short, Short, Medium, Medium ]
            [ Short, Short, Long, Short ]
            [ Short, Medium, Short, Medium ]
        )
        (LayoutChoices
            [ Short, Medium, Medium, Short ]
            [ Short, Long, Short, Short ]
            [ Short, Long, Long ]
            [ Medium, Short, Short, Medium ]
        )
        (LayoutChoices
            [ Medium, Short, Medium, Short ]
            [ Medium, Medium, Short, Short ]
            [ Medium, Medium, Long ]
            [ Medium, Long, Medium ]
        )
        (LayoutChoices
            [ Long, Short, Short, Short ]
            [ Long, Short, Long ]
            [ Long, Medium, Medium ]
            [ Long, Long, Short ]
        )


{-| Selects a layout using the high two bits for its group and the low two bits within that group. -}
selectLayout : Int -> List WordShape
selectLayout selector =
    shapeLayouts
        |> selectLayoutChoice ( Bitwise.and 8 selector /= 0, Bitwise.and 4 selector /= 0 )
        |> selectLayoutChoice ( Bitwise.and 2 selector /= 0, Bitwise.and 1 selector /= 0 )


{-| Selects one of four guaranteed choices using a pair of bits. -}
selectLayoutChoice : ( Bool, Bool ) -> LayoutChoices choice -> choice
selectLayoutChoice bits (LayoutChoices zero one two three) =
    case bits of
        ( False, False ) ->
            zero

        ( False, True ) ->
            one

        ( True, False ) ->
            two

        ( True, True ) ->
            three


{-| Lists each layout's selector and word lengths in the same order used for encoding. -}
indexedLayoutLengths : List ( Int, List Int )
indexedLayoutLengths =
    List.range 0 15
        |> List.map (selectLayout >> List.map shapeLength)
        |> List.indexedMap Tuple.pair


{-| Assigns middle-token bit widths by phrase length and whether a middle has already appeared. -}
planWords : PhraseLength -> MiddlePosition -> List WordShape -> List WordPlan
planWords phraseLength middlePosition shapes =
    let
        width =
            case ( phraseLength, middlePosition ) of
                ( FourWords, _ ) ->
                    FourBits

                ( ThreeWords, FirstMiddle ) ->
                    SixBits

                ( ThreeWords, LaterMiddle ) ->
                    FiveBits
    in
    case shapes of
        [] ->
            []

        Short :: rest ->
            ShortWord :: planWords phraseLength middlePosition rest

        Medium :: rest ->
            MediumWord width :: planWords phraseLength LaterMiddle rest

        Long :: rest ->
            LongWord width (if phraseLength == ThreeWords then FiveBits else FourBits)
                :: planWords phraseLength LaterMiddle rest


{-| Selects the ordered middle-digit widths for a three-word layout or a four-word layout. -}
middleWidths : List Int -> List Int
middleWidths layout =
    if List.length layout == 3 then
        [ 6, 5, 5, 5 ]

    else
        [ 4, 4 ]


{-| Renders each planned word from the bit buffer and joins them once exactly 64 bits are consumed. -}
renderWords : Tables -> PhraseRenderState -> Result String String
renderWords tables { layout, remainingBits, wordsReversed } =
    case layout of
        [] ->
            if remainingBits.offset < 64 then
                Err ("incomplete bits: " ++ String.fromInt remainingBits.offset ++ " of 64")

            else if remainingBits.offset > 64 then
                Err ("excess bits: " ++ String.fromInt remainingBits.offset ++ " of 64")

            else
                Ok (String.join " " (List.reverse wordsReversed))

        wordPlan :: rest ->
            Bits.read 8 remainingBits
                |> andThen
                    (\read ->
                        ModelLoader.beginning read.value tables
                            |> fromMaybe ("missing beginning for digit " ++ String.fromInt read.value)
                            |> Result.map
                                (\beginning ->
                                    { plan = suffixPlan wordPlan beginning
                                    , prefix = ""
                                    , remainingBits = read.remainingBits
                                    }
                                )
                    )
                |> andThen renderSuffix
                |> andThen
                    (\rendered ->
                        renderWords tables
                            { layout = rest
                            , remainingBits = rendered.remainingBits
                            , wordsReversed = rendered.word :: wordsReversed
                            }
                    )


{-| Chooses whether a beginning is followed by an ending, one middle, or two middles. -}
suffixPlan : WordPlan -> ModelLoader.Beginning -> SuffixPlan
suffixPlan word beginning =
    case word of
        ShortWord ->
            EndBeginning beginning

        MediumWord width ->
            FirstOfOne beginning width

        LongWord first second ->
            FirstOfTwo beginning first second

{-| Advances the suffix plan through middle tokens to an ending, carrying the prefix and remaining bits. -}
renderSuffix : SuffixRenderState -> Result String RenderedWord
renderSuffix state =
    case state.plan of
        EndBeginning beginning ->
            renderEnding (ModelLoader.beginningText beginning) (\digit -> ModelLoader.beginningEnding digit beginning) state

        FirstOfOne beginning width ->
            renderMiddle width (ModelLoader.beginningText beginning)
                (\digit -> ModelLoader.firstMiddle digit beginning |> Maybe.map EndMiddle)
                state

        FirstOfTwo beginning first second ->
            renderMiddle first (ModelLoader.beginningText beginning)
                (\digit -> ModelLoader.firstMiddle digit beginning |> Maybe.map (\middle -> SecondOfTwo middle second))
                state

        EndMiddle middle ->
            renderEnding (ModelLoader.middleText middle) (\digit -> ModelLoader.middleEnding digit middle) state

        SecondOfTwo middle width ->
            renderMiddle width (ModelLoader.middleText middle)
                (\digit -> ModelLoader.secondMiddle digit middle |> Maybe.map EndLast)
                state

        EndLast last ->
            renderEnding (ModelLoader.lastText last) (\digit -> ModelLoader.lastEnding digit last) state


{-| Reads a middle digit, appends the current token, and continues with the selected suffix plan. -}
renderMiddle : MiddleWidth -> String -> (Int -> Maybe SuffixPlan) -> SuffixRenderState -> Result String RenderedWord
renderMiddle width token choose state =
    Bits.read (widthBits width) state.remainingBits
        |> andThen
            (\read ->
                choose read.value
                    |> fromMaybe ("invalid middle digit: " ++ String.fromInt read.value)
                    |> Result.map
                        (\plan ->
                            { state
                                | plan = plan
                                , prefix = state.prefix ++ token
                                , remainingBits = read.remainingBits
                            }
                        )
            )
        |> andThen renderSuffix


{-| Converts a middle-token width to its bit count. -}
widthBits : MiddleWidth -> Int
widthBits width =
    case width of
        FourBits ->
            4

        FiveBits ->
            5

        SixBits ->
            6


{-| Reads a five-bit ending digit and completes the word, or reports an invalid digit. -}
renderEnding : String -> (Int -> Maybe String) -> SuffixRenderState -> Result String RenderedWord
renderEnding token choose state =
    Bits.read 5 state.remainingBits
        |> andThen
            (\read ->
                choose read.value
                    |> fromMaybe ("invalid ending digit: " ++ String.fromInt read.value)
                    |> Result.map
                        (\ending ->
                            { word = state.prefix ++ token ++ ending
                            , remainingBits = read.remainingBits
                            }
                        )
            )


{-| Matches a beginning and parses the rest of a word into its token digits. -}
parseWord : ModelLoader.DecodingTables -> String -> Maybe (List Int)
parseWord tables word =
    matchToken tables.tokens tables.beginnings word
        |> Maybe.andThen
            (\matched ->
                parseSuffix tables
                    { previousToken = matched.tokenIndex
                    , remainingText = matched.remainingText
                    , middlesRemaining = 2
                    , digitsReversed = [ matched.digit ]
                    }
            )


{-| Matches context-dependent middles and a final ending, allowing at most two middles. -}
parseSuffix : ModelLoader.DecodingTables -> SuffixParseState -> Maybe (List Int)
parseSuffix tables { previousToken, remainingText, middlesRemaining, digitsReversed } =
    Dict.get previousToken tables.contextRows
        |> Maybe.andThen
            (\context ->
                case ( Array.get context tables.endingRows |> Maybe.andThen (\row -> matchToken tables.tokens row remainingText), middlesRemaining ) of
                    ( Just matched, _ ) ->
                        if matched.remainingText == "" then
                            Just (List.reverse (matched.digit :: digitsReversed))

                        else
                            Nothing

                    ( Nothing, 0 ) ->
                        Nothing

                    ( Nothing, _ ) ->
                        Array.get context tables.middleRows
                            |> Maybe.andThen (\row -> matchToken tables.tokens row remainingText)
                            |> Maybe.andThen
                                (\matched ->
                                    parseSuffix tables
                                        { previousToken = matched.tokenIndex
                                        , remainingText = matched.remainingText
                                        , middlesRemaining = middlesRemaining - 1
                                        , digitsReversed = matched.digit :: digitsReversed
                                        }
                                )

            )


{-| Finds the first row token that prefixes the remaining text and returns its digit and remainder. -}
matchToken : Array (Maybe String) -> Array Int -> String -> Maybe TokenMatch
matchToken tokens row remaining =
    let
        lookupToken token =
            Array.get token tokens |> Maybe.withDefault Nothing |> Maybe.map (Tuple.pair token)

        findPrefix digit =
            let
                candidate =
                    Array.get digit row
                        |> Maybe.andThen lookupToken
                        |> Maybe.map (\( token, text ) -> ( token, text, String.startsWith text remaining ))
            in
            case candidate of
                Just ( token, text, True ) ->
                    Just
                        { digit = digit
                        , tokenIndex = token
                        , remainingText = String.dropLeft (String.length text) remaining
                        }

                Just ( _, _, False ) ->
                    findPrefix (digit + 1)

                Nothing ->
                    if digit < Array.length row then
                        findPrefix (digit + 1)

                    else
                        Nothing
    in
    findPrefix 0


{-| Packs word digits least-significant bit first, rejecting invalid widths, values, or total bit counts. -}
packWords : PhrasePackingState -> Result String Bits.Buffer
packWords { wordIndex, wordDigits, remainingWidths, bits } =
    case wordDigits of
        [] ->
            if not (List.isEmpty remainingWidths) then
                Err ("unused middle widths: " ++ String.fromInt (List.length remainingWidths))

            else if bits.offset < 64 then
                Err ("incomplete bits: " ++ String.fromInt bits.offset ++ " of 64")

            else if bits.offset > 64 then
                Err ("excess bits: " ++ String.fromInt bits.offset ++ " of 64")

            else
                Ok bits

        digits :: rest ->
            let
                middleCount =
                    List.length digits - 2

                wordWidths =
                    8 :: (List.take middleCount remainingWidths ++ [ 5 ])

                invalid =
                    List.map2 Tuple.pair wordWidths digits
                        |> List.indexedMap Tuple.pair
                        |> List.filter (\( _, ( width, digit ) ) -> digit < 0 || digit >= 2 ^ width)
                        |> List.head
            in
            if List.length wordWidths /= List.length digits then
                Err ("word " ++ String.fromInt wordIndex ++ ": missing middle widths")

            else
                case invalid of
                    Just ( digitIndex, ( width, digit ) ) ->
                        Err ("word " ++ String.fromInt wordIndex ++ " digit " ++ String.fromInt digitIndex ++ ": value " ++ String.fromInt digit ++ " does not fit in " ++ String.fromInt width ++ " bits")

                    Nothing ->
                        List.map2 Tuple.pair wordWidths digits
                            |> List.foldl (\( width, digit ) buffer -> andThen (Bits.write { width = width, value = digit }) buffer) (Ok bits)
                            |> andThen
                                (\nextBits ->
                                    packWords
                                        { wordIndex = wordIndex + 1
                                        , wordDigits = rest
                                        , remainingWidths = List.drop middleCount remainingWidths
                                        , bits = nextBits
                                        }
                                )
