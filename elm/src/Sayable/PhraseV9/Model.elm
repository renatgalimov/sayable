module Sayable.PhraseV9.Model exposing (ModelError, Tables, load)

import Array exposing (Array)
import Bitwise
import Bytes exposing (Bytes)
import Bytes.Decode as Decode exposing (Decoder)
import Dict exposing (Dict)


type alias ModelError =
    String


type alias Tables =
    { tokens : Array String
    , beginnings : Array Int
    , middleRows : Array (Array Int)
    , endingRows : Array (Array Int)
    , contextRows : Dict Int Int
    }


load : Bytes -> Result ModelError Tables
load bytes =
    Decode.decode (modelDecoder (Bytes.width bytes)) bytes
        |> Maybe.withDefault (Err "Unable to decode model bytes")


readArray : Int -> Decoder (Array Int)
readArray count =
    Decode.loop ( count, [] )
        (\( remaining, items ) ->
            if remaining == 0 then
                Decode.succeed (Decode.Done (Array.fromList (List.reverse items)))

            else
                Decode.map (\item -> Decode.Loop ( remaining - 1, item :: items )) Decode.unsignedInt8
        )


modelDecoder : Int -> Decoder (Result ModelError Tables)
modelDecoder width =
    Decode.map3 (\header bits count -> ( header, bits, count ))
        (Decode.string 10)
        (readArray 85)
        Decode.unsignedInt8
        |> Decode.andThen (decodeModelBody width)


decodeModelBody : Int -> ( String, Array Int, Int ) -> Decoder (Result ModelError Tables)
decodeModelBody width ( header, bits, count ) =
    if header /= "\u{0009}phrase-v9" then
        Decode.succeed (Err "Invalid model header")

    else if width /= 81504 + 2 * count then
        Decode.succeed (Err ("Invalid model length: expected " ++ String.fromInt (81504 + 2 * count) ++ " bytes, received " ++ String.fromInt width))

    else
        Decode.map5 (build bits)
            (readArray (2 * count))
            (readArray 1024)
            (readArray 256)
            (readArray 256)
            (readArray 49152)
            |> Decode.andThen decodeModelRows


decodeModelRows : (Array Int -> Array Int -> Result ModelError Tables) -> Decoder (Result ModelError Tables)
decodeModelRows buildTables =
    Decode.map2 buildTables (readArray 6144) (readArray 24576)


get : Int -> Array Int -> Int
get index values =
    Array.get index values |> Maybe.withDefault 0


spelling : Int -> Int -> String
spelling size code =
    if size == 2 then
        String.fromList [ Char.fromCode (97 + code // 26), Char.fromCode (97 + modBy 26 code) ]

    else
        String.fromList [ Char.fromCode (97 + code // 676), Char.fromCode (97 + modBy 26 (code // 26)), Char.fromCode (97 + modBy 26 code) ]


build : Array Int -> Array Int -> Array Int -> Array Int -> Array Int -> Array Int -> Array Int -> Array Int -> Result ModelError Tables
build bits tripleBytes refs refHigh deltas middle middleHigh endings =
    let
        pairCodes =
            List.range 0 675 |> List.filter (\i -> Bitwise.and (get (i // 8) bits) (Bitwise.shiftLeftBy (modBy 8 i) 1) /= 0)

        tripleCodes =
            List.range 0 (Array.length tripleBytes // 2 - 1)
                |> List.map (\i -> 256 * get (2 * i) tripleBytes + get (2 * i + 1) tripleBytes)

        pool =
            Array.fromList (List.map (spelling 2) pairCodes ++ List.map (spelling 3) tripleCodes)

        refAt i =
            get i refs + 256 * Bitwise.and 3 (Bitwise.shiftRightZfBy (2 * modBy 4 i) (get (i // 4) refHigh))

        tokens =
            Array.initialize 1024 (\i -> Array.get (refAt i) pool |> Maybe.withDefault "")

        beginnings =
            Array.initialize 256 (\i -> modBy 256 (i + get i deltas))

        middleAt i =
            512 + get i middle + 256 * Bitwise.and 1 (Bitwise.shiftRightZfBy (modBy 8 i) (get (i // 8) middleHigh))

        middleRows =
            Array.initialize 768 (\row -> Array.initialize 64 (\i -> middleAt (row * 64 + i)))

        endingRows =
            Array.initialize 768 (\row -> Array.initialize 32 (\i -> 256 + get (row * 32 + i) endings))

        validToken ( i, text ) =
            String.length text == 2 || (i >= 256 && i < 512 && String.length text == 3)

        validRow row =
            prefixFree tokens (Array.toList (Array.get row middleRows |> Maybe.withDefault Array.empty) ++ Array.toList (Array.get row endingRows |> Maybe.withDefault Array.empty))

        firstInvalidReference =
            List.range 0 1023 |> List.filter (\i -> refAt i >= Array.length pool) |> List.head

        firstInvalidToken =
            Array.toIndexedList tokens |> List.filter (not << validToken) |> List.head


        firstInvalidTriple =
            List.filter (\i -> i >= 17576) tripleCodes |> List.head
    in
    if Bitwise.and 240 (get 84 bits) /= 0 then
        Err "Invalid token pool: reserved pair bits are set"

    else if List.length pairCodes /= 512 then
        Err ("Invalid token pool: expected 512 pairs, received " ++ String.fromInt (List.length pairCodes))

    else if not (strictlyIncreasing tripleCodes) then
        Err "Invalid token pool: triple codes are not strictly increasing"

    else
        case ( firstInvalidTriple, firstInvalidReference, firstInvalidToken ) of
            ( Just code, _, _ ) ->
                Err ("Invalid token pool: triple code " ++ String.fromInt code ++ " is out of range")

            ( _, Just i, _ ) ->
                Err ("Invalid token reference at index " ++ String.fromInt i ++ ": " ++ String.fromInt (refAt i) ++ " (pool size " ++ String.fromInt (Array.length pool) ++ ")")

            ( _, _, Just ( i, _ ) ) ->
                Err ("Invalid token at index " ++ String.fromInt i ++ ": expected a two-letter token")

            _ ->
                if not (prefixFree tokens (Array.toList beginnings)) then
                    Err "Invalid beginnings: tokens are not prefix-free"

                else
                    case List.range 0 767 |> List.filter (not << validRow) |> List.head of
                        Just row ->
                            Err ("Invalid context row " ++ String.fromInt row ++ ": tokens are not prefix-free")

                        Nothing ->
                            Ok
                                { tokens = tokens
                                , beginnings = beginnings
                                , middleRows = middleRows
                                , endingRows = endingRows
                                , contextRows = Array.toList beginnings ++ List.range 512 1023 |> List.indexedMap (\i token -> ( token, i )) |> Dict.fromList
                                }


strictlyIncreasing : List Int -> Bool
strictlyIncreasing values =
    case values of
        a :: b :: rest ->
            a < b && strictlyIncreasing (b :: rest)

        _ ->
            True


prefixFree : Array String -> List Int -> Bool
prefixFree tokens ids =
    let
        check words =
            case words of
                a :: b :: rest ->
                    not (String.startsWith a b) && check (b :: rest)

                _ ->
                    True
    in
    ids |> List.filterMap (\i -> Array.get i tokens) |> List.sort |> check
