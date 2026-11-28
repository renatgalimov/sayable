module Sayable.PhraseV9 exposing (DecodeError(..), EncodeError(..), Model, ModelError, decode, encode, loadModel)

import Array exposing (Array)
import Dict exposing (Dict)
import Bytes exposing (Bytes)
import Sayable.PhraseV9.Bits as Bits
import Sayable.PhraseV9.Model as ModelLoader


type Model
    = Model Tables


type alias ModelError =
    ModelLoader.ModelError


type EncodeError
    = InvalidHex String
    | RenderError


type DecodeError
    = InvalidPhrase String


type alias Tables =
    ModelLoader.Tables


loadModel : Bytes -> Result ModelError Model
loadModel bytes =
    ModelLoader.load bytes |> Result.map Model


encode : Model -> String -> Result EncodeError String
encode (Model tables) hexadecimal =
    Bits.fromHex hexadecimal
        |> Result.mapError InvalidHex
        |> Result.andThen (\bits -> renderBits tables bits |> Result.fromMaybe RenderError)


renderBits : Tables -> Bits.Buffer -> Maybe String
renderBits tables bits =
    let
        ( layoutIndex, phraseBits ) =
            Bits.read 4 bits
    in
    Array.get layoutIndex layouts
        |> Maybe.andThen (\layout -> renderWords tables layout (middleWidths layout) phraseBits [])


decode : Model -> String -> Result DecodeError String
decode (Model tables) phrase =
    splitPhrase phrase
        |> Result.andThen validateWordCount
        |> Result.andThen (parseWords tables)
        |> Result.andThen decodeWordDigits


splitPhrase : String -> Result DecodeError (List String)
splitPhrase phrase =
    if String.length phrase > 27 then
        Err (InvalidPhrase ("too long: " ++ String.fromInt (String.length phrase)))

    else
        Ok (String.split " " phrase)


validateWordCount : List String -> Result DecodeError (List String)
validateWordCount words =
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
                (parseWord tables word |> Result.fromMaybe (InvalidPhrase ("invalid word: " ++ word)))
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
        |> Result.fromMaybe (InvalidPhrase "invalid word layout")
        |> Result.andThen
            (\( layoutIndex, _ ) ->
                packWords wordDigits (middleWidths layout) (Bits.write 4 layoutIndex Bits.empty)
                    |> Maybe.map Bits.toHex
                    |> Result.fromMaybe (InvalidPhrase "word digits out of range")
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


renderWords : Tables -> List Int -> List Int -> Bits.Buffer -> List String -> Maybe String
renderWords tables layout widths bits words =
    case layout of
        [] ->
            if List.isEmpty widths && Bits.isFull bits then
                Just (String.join " " (List.reverse words))

            else
                Nothing

        length :: rest ->
            let
                ( digit, remaining ) =
                    Bits.read 8 bits
            in
            Array.get digit tables.beginnings
                |> Maybe.andThen (\token -> renderSuffix tables token (length - 2) widths remaining "")
                |> Maybe.andThen (\( word, nextWidths, nextBits ) -> renderWords tables rest nextWidths nextBits (word :: words))


renderSuffix : Tables -> Int -> Int -> List Int -> Bits.Buffer -> String -> Maybe ( String, List Int, Bits.Buffer )
renderSuffix tables previous middles widths bits prefix =
    Maybe.map2 Tuple.pair (Array.get previous tables.tokens) (Dict.get previous tables.contextRows)
        |> Maybe.andThen
            (\( text, context ) ->
                case ( middles, widths ) of
                    ( 0, _ ) ->
                        let
                            ( digit, remaining ) =
                                Bits.read 5 bits
                        in
                        Array.get context tables.endingRows
                            |> Maybe.andThen (Array.get digit)
                            |> Maybe.andThen (\token -> Array.get token tables.tokens)
                            |> Maybe.map (\ending -> ( prefix ++ text ++ ending, widths, remaining ))

                    ( _, width :: rest ) ->
                        let
                            ( digit, remaining ) =
                                Bits.read width bits
                        in
                        Array.get context tables.middleRows
                            |> Maybe.andThen (Array.get digit)
                            |> Maybe.andThen (\token -> renderSuffix tables token (middles - 1) rest remaining (prefix ++ text))

                    ( _, [] ) ->
                        Nothing
            )


parseWord : Tables -> String -> Maybe (List Int)
parseWord tables word =
    matchToken tables.tokens tables.beginnings word
        |> Maybe.andThen (\( digit, token, rest ) -> parseSuffix tables token rest 2 [ digit ])


parseSuffix : Tables -> Int -> String -> Int -> List Int -> Maybe (List Int)
parseSuffix tables previous remaining middles digits =
    Dict.get previous tables.contextRows
        |> Maybe.andThen
            (\context ->
                case ( Array.get context tables.endingRows |> Maybe.andThen (\row -> matchToken tables.tokens row remaining), middles ) of
                    ( Just ( digit, _, "" ), _ ) ->
                        Just (List.reverse (digit :: digits))

                    ( Nothing, 0 ) ->
                        Nothing

                    ( Nothing, _ ) ->
                        Array.get context tables.middleRows
                            |> Maybe.andThen (\row -> matchToken tables.tokens row remaining)
                            |> Maybe.andThen (\( digit, token, rest ) -> parseSuffix tables token rest (middles - 1) (digit :: digits))

                    _ ->
                        Nothing
            )


matchToken : Array String -> Array Int -> String -> Maybe ( Int, Int, String )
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
                    Just ( digit, token, String.dropLeft (String.length text) remaining )

                Just ( _, _, False ) ->
                    findPrefix (digit + 1)

                Nothing ->
                    Nothing
    in
    findPrefix 0


packWords : List (List Int) -> List Int -> Bits.Buffer -> Maybe Bits.Buffer
packWords words widths bits =
    case words of
        [] ->
            if List.isEmpty widths && Bits.isFull bits then
                Just bits

            else
                Nothing

        digits :: rest ->
            let
                middleCount =
                    List.length digits - 2

                wordWidths =
                    8 :: (List.take middleCount widths ++ [ 5 ])

                next =
                    List.map2 Tuple.pair wordWidths digits
                        |> List.foldl (\( width, digit ) buffer -> Bits.write width digit buffer) bits
            in
            if List.length wordWidths /= List.length digits || List.any identity (List.map2 (\width digit -> digit >= 2 ^ width) wordWidths digits) then
                Nothing

            else
                packWords rest (List.drop middleCount widths) next
