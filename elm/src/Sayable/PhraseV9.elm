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
    | RenderError String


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
        |> Result.andThen (\bits -> renderBits tables bits |> Result.mapError RenderError)


renderBits : Tables -> Bits.Buffer -> Result String String
renderBits tables bits =
    Bits.read 4 bits
        |> Result.andThen
            (\( layoutIndex, phraseBits ) ->
                Array.get layoutIndex layouts
                    |> Result.fromMaybe ("invalid layout index: " ++ String.fromInt layoutIndex)
                    |> Result.andThen (\layout -> renderWords tables layout (middleWidths layout) phraseBits [])
            )


decode : Model -> String -> Result DecodeError String
decode (Model tables) phrase =
    splitPhrase phrase
        |> Result.andThen (parseWords tables)
        |> Result.andThen decodeWordDigits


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
        |> Result.fromMaybe (InvalidPhrase ("invalid word layout: " ++ String.join "," (List.map String.fromInt layout)))
        |> Result.andThen
            (\( layoutIndex, _ ) ->
                Bits.write 4 layoutIndex Bits.empty
                    |> Result.andThen (packWords 0 wordDigits (middleWidths layout))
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


renderWords : Tables -> List Int -> List Int -> Bits.Buffer -> List String -> Result String String
renderWords tables layout widths bits words =
    case layout of
        [] ->
            if not (List.isEmpty widths) then
                Err ("unused middle widths: " ++ String.fromInt (List.length widths))

            else if bits.offset < 64 then
                Err ("incomplete bits: " ++ String.fromInt bits.offset ++ " of 64")

            else if bits.offset > 64 then
                Err ("excess bits: " ++ String.fromInt bits.offset ++ " of 64")

            else
                Ok (String.join " " (List.reverse words))

        length :: rest ->
            Bits.read 8 bits
                |> Result.andThen
                    (\( digit, remaining ) ->
                        Array.get digit tables.beginnings
                            |> Result.fromMaybe ("missing beginning for digit " ++ String.fromInt digit)
                            |> Result.andThen (\token -> renderSuffix tables token (length - 2) widths remaining "")
                            |> Result.andThen (\( word, nextWidths, nextBits ) -> renderWords tables rest nextWidths nextBits (word :: words))
                    )


renderSuffix : Tables -> Int -> Int -> List Int -> Bits.Buffer -> String -> Result String ( String, List Int, Bits.Buffer )
renderSuffix tables previous middles widths bits prefix =
    Result.map2 Tuple.pair
        (Array.get previous tables.tokens |> Result.fromMaybe ("missing token " ++ String.fromInt previous))
        (Dict.get previous tables.contextRows |> Result.fromMaybe ("missing context for token " ++ String.fromInt previous))
        |> Result.andThen
            (\( text, context ) ->
                case ( middles, widths ) of
                    ( 0, _ ) ->
                        Bits.read 5 bits
                            |> Result.andThen
                                (\( digit, remaining ) ->
                                    Array.get context tables.endingRows
                                        |> Result.fromMaybe ("missing ending row " ++ String.fromInt context)
                                        |> Result.andThen (\row -> Array.get digit row |> Result.fromMaybe ("missing ending digit " ++ String.fromInt digit ++ " in row " ++ String.fromInt context))
                                        |> Result.andThen (\token -> Array.get token tables.tokens |> Result.fromMaybe ("missing ending token " ++ String.fromInt token))
                                        |> Result.map (\ending -> ( prefix ++ text ++ ending, widths, remaining ))
                                )

                    ( _, width :: rest ) ->
                        Bits.read width bits
                            |> Result.andThen
                                (\( digit, remaining ) ->
                                    Array.get context tables.middleRows
                                        |> Result.fromMaybe ("missing middle row " ++ String.fromInt context)
                                        |> Result.andThen (\row -> Array.get digit row |> Result.fromMaybe ("missing middle digit " ++ String.fromInt digit ++ " in row " ++ String.fromInt context))
                                        |> Result.andThen (\token -> renderSuffix tables token (middles - 1) rest remaining (prefix ++ text))
                                )

                    ( _, [] ) ->
                        Err ("missing middle width after token " ++ String.fromInt previous)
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


packWords : Int -> List (List Int) -> List Int -> Bits.Buffer -> Result String Bits.Buffer
packWords wordIndex words widths bits =
    case words of
        [] ->
            if not (List.isEmpty widths) then
                Err ("unused middle widths: " ++ String.fromInt (List.length widths))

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
                    8 :: (List.take middleCount widths ++ [ 5 ])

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
                            |> List.foldl (\( width, digit ) buffer -> Result.andThen (Bits.write width digit) buffer) (Ok bits)
                            |> Result.andThen (packWords (wordIndex + 1) rest (List.drop middleCount widths))
