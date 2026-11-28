module Sayable.PhraseV9.Bits exposing (BitField, Buffer, ReadBits, empty, fromHex, isFull, read, toHex, write)

import Array exposing (Array)
import Result exposing (andThen)


type alias Buffer =
    { octets : Array Int, offset : Int }


type alias ReadBits =
    { value : Int
    , remainingBits : Buffer
    }


type alias BitField =
    { width : Int
    , value : Int
    }


{-| An all-zero 64-bit buffer with its offset at zero. -}
empty : Buffer
empty =
    { octets = Array.repeat 8 0, offset = 0 }


{-| Parse 16 lowercase hex digits into a buffer at offset zero, or return an error. -}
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


{-| Return whether the offset has reached the 64-bit capacity. -}
isFull : Buffer -> Bool
isFull buffer =
    buffer.offset == 64


{-| Reject invalid buffers, widths outside 0..53, or operations exceeding the 64-bit capacity. -}
validate : String -> Int -> Buffer -> Result String ()
validate operation width buffer =
    let
        details =
            operation ++ " at offset " ++ String.fromInt buffer.offset ++ " with width " ++ String.fromInt width ++ " and capacity 64: "
    in
    if Array.length buffer.octets /= 8 then
        Err (details ++ "expected 8 octets, got " ++ String.fromInt (Array.length buffer.octets))

    else if Array.toList buffer.octets |> List.any (\byte -> byte < 0 || byte > 255) then
        Err (details ++ "invalid octet (expected 0..255)")

    else if buffer.offset < 0 || buffer.offset > 64 then
        Err (details ++ "invalid offset")

    -- A wider digit cannot be represented exactly by Elm's JavaScript runtime.
    else if width < 0 || width > 53 then
        Err (details ++ "invalid width (expected 0..53)")

    else if width > 64 - buffer.offset then
        Err (details ++ "exceeds capacity")

    else
        Ok ()


{-| Read up to 53 bits least-significant bit first and advance the offset by width, or return an error. -}
read : Int -> Buffer -> Result String ReadBits
read width buffer =
    validate "read" width buffer
        |> Result.map
            (\_ ->
                let
                    bit index =
                        let
                            position = buffer.offset + index
                            byte = Array.get (position // 8) buffer.octets |> Maybe.withDefault 0
                        in
                        modBy 2 (byte // (2 ^ modBy 8 position)) * (2 ^ index)
                in
                { value = List.range 0 (width - 1) |> List.map bit |> List.sum
                , remainingBits = { buffer | offset = buffer.offset + width }
                }
            )


{-| Write up to 53 bits least-significant bit first and advance the offset by width, or reject invalid input. -}
write : BitField -> Buffer -> Result String Buffer
write { width, value } buffer =
    validate "write" width buffer
        |> andThen
            (\_ ->
                if value < 0 || value >= 2 ^ width then
                    Err ("write at offset " ++ String.fromInt buffer.offset ++ " with width " ++ String.fromInt width ++ " and capacity 64: invalid value " ++ String.fromInt value)

                else
                    let
                        put index octets =
                            let
                                position = buffer.offset + index
                                byteIndex = position // 8
                                byte = Array.get byteIndex octets |> Maybe.withDefault 0
                                place = 2 ^ modBy 8 position
                                old = modBy 2 (byte // place)
                                bit = modBy 2 (value // (2 ^ index))
                            in
                            Array.set byteIndex (byte + (bit - old) * place) octets
                    in
                    Ok
                        { octets = List.foldl put buffer.octets (List.range 0 (width - 1))
                        , offset = buffer.offset + width
                        }
            )


{-| Render octets as lowercase hex, most-significant octet first, regardless of offset. -}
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
