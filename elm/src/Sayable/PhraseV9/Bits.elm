module Sayable.PhraseV9.Bits exposing (Buffer, empty, fromHex, isFull, read, toHex, write)

import Array exposing (Array)


type alias Buffer =
    { octets : Array Int, offset : Int }


empty : Buffer
empty =
    { octets = Array.repeat 8 0, offset = 0 }


fromHex : String -> Result String Buffer
fromHex hexadecimal =
    let
        nibble ( index, char ) =
            if char >= '0' && char <= '9' then
                Ok (Char.toCode char - Char.toCode '0')

            else if char >= 'a' && char <= 'f' then
                Ok (Char.toCode char - Char.toCode 'a' + 10)

            else
                Err ("invalid character at position " ++ String.fromInt index ++ ": " ++ String.fromChar char)

        add char result =
            Result.map2 (\digits digit -> digit :: digits) result (nibble char)

        octets nibbles =
            case nibbles of
                low :: high :: rest ->
                    (low + 16 * high) :: octets rest

                _ ->
                    []
    in
    if String.length hexadecimal /= 16 then
        Err ("invalid length: " ++ String.fromInt (String.length hexadecimal))

    else
        hexadecimal
            |> String.toList
            |> List.indexedMap Tuple.pair
            |> List.foldl add (Ok [])
            |> Result.map (\digits -> { octets = Array.fromList (octets digits), offset = 0 })


isFull : Buffer -> Bool
isFull buffer =
    buffer.offset == 64


read : Int -> Buffer -> ( Int, Buffer )
read width buffer =
    let
        bit index =
            let
                position = buffer.offset + index
                byte = Array.get (position // 8) buffer.octets |> Maybe.withDefault 0
            in
            modBy 2 (byte // (2 ^ modBy 8 position)) * (2 ^ index)
    in
    ( List.range 0 (width - 1) |> List.map bit |> List.sum
    , { buffer | offset = buffer.offset + width }
    )


write : Int -> Int -> Buffer -> Buffer
write width digit buffer =
    let
        put index octets =
            let
                position = buffer.offset + index
                byteIndex = position // 8
                byte = Array.get byteIndex octets |> Maybe.withDefault 0
                bit = modBy 2 (digit // (2 ^ index))
            in
            Array.set byteIndex (byte + bit * (2 ^ modBy 8 position)) octets
    in
    { octets = List.foldl put buffer.octets (List.range 0 (width - 1))
    , offset = buffer.offset + width
    }


toHex : Buffer -> String
toHex buffer =
    let
        hex digit =
            if digit < 10 then
                Char.fromCode (Char.toCode '0' + digit)

            else
                Char.fromCode (Char.toCode 'a' + digit - 10)

        render byte =
            [ hex (byte // 16), hex (modBy 16 byte) ]
    in
    buffer.octets |> Array.toList |> List.reverse |> List.concatMap render |> String.fromList
