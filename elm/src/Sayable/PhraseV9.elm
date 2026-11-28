module Sayable.PhraseV9 exposing (DecodeError(..), EncodeError(..), Model, ModelError, decode, encode, loadModel)

import Array exposing (Array)
import Dict exposing (Dict)
import Bytes exposing (Bytes)
import Result exposing (andThen, fromMaybe)
import Sayable.PhraseV9.Bits as Bits
import Sayable.PhraseV9.Model as ModelLoader


type Model
    = Model Tables


type alias ModelError =
    ModelLoader.ModelError


type EncodeError
    = InvalidHex String
    | RenderError String


type DecodeError
    = InvalidPhrase String


type alias Tables =
    ModelLoader.Tables


type alias PhraseRenderState =
    { layout : List Int
    , remainingWidths : List Int
    , remainingBits : Bits.Buffer
    , wordsReversed : List String
    }


type alias SuffixRenderState =
    { previousToken : Int
    , middlesRemaining : Int
    , prefix : String
    , remainingWidths : List Int
    , remainingBits : Bits.Buffer
    }


type alias RenderedWord =
    { word : String
    , remainingWidths : List Int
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


loadModel : Bytes -> Result ModelError Model
loadModel bytes =
    ModelLoader.load bytes |> Result.map Model


encode : Model -> String -> Result EncodeError String
encode (Model tables) hexadecimal =
    Bits.fromHex hexadecimal
        |> Result.mapError InvalidHex
        |> andThen (\bits -> renderBits tables bits |> Result.mapError RenderError)


renderBits : Tables -> Bits.Buffer -> Result String String
renderBits tables bits =
    Bits.read 4 bits
        |> andThen
            (\{ value, remainingBits } ->
                Array.get value layouts
                    |> fromMaybe ("invalid layout index: " ++ String.fromInt value)
                    |> andThen
                        (\layout ->
                            renderWords tables
                                { layout = layout
                                , remainingWidths = middleWidths layout
                                , remainingBits = remainingBits
                                , wordsReversed = []
                                }
                        )
            )


decode : Model -> String -> Result DecodeError String
decode (Model tables) phrase =
    splitPhrase phrase
        |> andThen (parseWords tables)
        |> andThen decodeWordDigits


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


parseWords : Tables -> List String -> Result DecodeError (List (List Int))
parseWords tables words =
    List.foldr
        (\word parsed ->
            Result.map2 (::)
                (parseWord tables word |> fromMaybe (InvalidPhrase ("invalid word: " ++ word)))
                parsed
        )
        (Ok [])
        words


decodeWordDigits : List (List Int) -> Result DecodeError String
decodeWordDigits wordDigits =
    let
        layout =
            List.map List.length wordDigits
    in
    layouts
        |> Array.toIndexedList
        |> List.filter (\( _, lengths ) -> lengths == layout)
        |> List.head
        |> fromMaybe (InvalidPhrase ("invalid word layout: " ++ String.join "," (List.map String.fromInt layout)))
        |> andThen
            (\( layoutIndex, _ ) ->
                Bits.write { width = 4, value = layoutIndex } Bits.empty
                    |> andThen
                        (\bits ->
                            packWords
                                { wordIndex = 0
                                , wordDigits = wordDigits
                                , remainingWidths = middleWidths layout
                                , bits = bits
                                }
                        )
                    |> Result.map Bits.toHex
                    |> Result.mapError InvalidPhrase
            )


layouts : Array (List Int)
layouts =
    let
        enumerate remaining slots =
            if remaining == 0 then
                [ [] ]

            else if remaining < 0 || slots == 0 then
                []

            else
                List.concatMap (\length -> List.map ((::) length) (enumerate (remaining - length) (slots - 1))) [ 2, 3, 4 ]
    in
    Array.fromList (enumerate 10 4)


middleWidths : List Int -> List Int
middleWidths layout =
    if List.length layout == 3 then
        [ 6, 5, 5, 5 ]

    else
        [ 4, 4 ]


renderWords : Tables -> PhraseRenderState -> Result String String
renderWords tables { layout, remainingWidths, remainingBits, wordsReversed } =
    case layout of
        [] ->
            if not (List.isEmpty remainingWidths) then
                Err ("unused middle widths: " ++ String.fromInt (List.length remainingWidths))

            else if remainingBits.offset < 64 then
                Err ("incomplete bits: " ++ String.fromInt remainingBits.offset ++ " of 64")

            else if remainingBits.offset > 64 then
                Err ("excess bits: " ++ String.fromInt remainingBits.offset ++ " of 64")

            else
                Ok (String.join " " (List.reverse wordsReversed))

        length :: rest ->
            Bits.read 8 remainingBits
                |> andThen
                    (\read ->
                        Array.get read.value tables.beginnings
                            |> fromMaybe ("missing beginning for digit " ++ String.fromInt read.value)
                            |> andThen
                                (\token ->
                                    renderSuffix tables
                                        { previousToken = token
                                        , middlesRemaining = length - 2
                                        , prefix = ""
                                        , remainingWidths = remainingWidths
                                        , remainingBits = read.remainingBits
                                        }
                                )
                            |> andThen
                                (\rendered ->
                                    renderWords tables
                                        { layout = rest
                                        , remainingWidths = rendered.remainingWidths
                                        , remainingBits = rendered.remainingBits
                                        , wordsReversed = rendered.word :: wordsReversed
                                        }
                                )
                    )


renderSuffix : Tables -> SuffixRenderState -> Result String RenderedWord
renderSuffix tables { previousToken, middlesRemaining, remainingWidths, remainingBits, prefix } =
    Result.map2 Tuple.pair
        (Array.get previousToken tables.tokens |> fromMaybe ("missing token " ++ String.fromInt previousToken))
        (Dict.get previousToken tables.contextRows |> fromMaybe ("missing context for token " ++ String.fromInt previousToken))
        |> andThen
            (\( text, context ) ->
                case ( middlesRemaining, remainingWidths ) of
                    ( 0, _ ) ->
                        Bits.read 5 remainingBits
                            |> andThen
                                (\read ->
                                    Array.get context tables.endingRows
                                        |> fromMaybe ("missing ending row " ++ String.fromInt context)
                                        |> andThen (\row -> Array.get read.value row |> fromMaybe ("missing ending digit " ++ String.fromInt read.value ++ " in row " ++ String.fromInt context))
                                        |> andThen (\token -> Array.get token tables.tokens |> fromMaybe ("missing ending token " ++ String.fromInt token))
                                        |> Result.map
                                            (\ending ->
                                                { word = prefix ++ text ++ ending
                                                , remainingWidths = remainingWidths
                                                , remainingBits = read.remainingBits
                                                }
                                            )
                                )

                    ( _, width :: rest ) ->
                        Bits.read width remainingBits
                            |> andThen
                                (\read ->
                                    Array.get context tables.middleRows
                                        |> fromMaybe ("missing middle row " ++ String.fromInt context)
                                        |> andThen (\row -> Array.get read.value row |> fromMaybe ("missing middle digit " ++ String.fromInt read.value ++ " in row " ++ String.fromInt context))
                                        |> andThen
                                            (\token ->
                                                renderSuffix tables
                                                    { previousToken = token
                                                    , middlesRemaining = middlesRemaining - 1
                                                    , prefix = prefix ++ text
                                                    , remainingWidths = rest
                                                    , remainingBits = read.remainingBits
                                                    }
                                            )
                                )

                    ( _, [] ) ->
                        Err ("missing middle width after token " ++ String.fromInt previousToken)
            )


parseWord : Tables -> String -> Maybe (List Int)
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


parseSuffix : Tables -> SuffixParseState -> Maybe (List Int)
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


matchToken : Array String -> Array Int -> String -> Maybe TokenMatch
matchToken tokens row remaining =
    let
        lookupToken token =
            Array.get token tokens |> Maybe.map (Tuple.pair token)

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
                    Nothing
    in
    findPrefix 0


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
