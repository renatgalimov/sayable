port module CheckBits exposing (main)

import Array
import Json.Encode as Encode
import Platform
import Sayable.PhraseV9.Bits as Bits


port results : Encode.Value -> Cmd msg


buffer : Bits.Buffer -> Encode.Value
buffer value =
    Encode.object
        [ ( "octets", Encode.array Encode.int value.octets )
        , ( "offset", Encode.int value.offset )
        ]


result : (a -> Encode.Value) -> Result String a -> Encode.Value
result encode value =
    case value of
        Err message ->
            Encode.object [ ( "error", Encode.string message ) ]

        Ok actual ->
            encode actual


writeResult : Result String Bits.Buffer -> Encode.Value
writeResult =
    result (\actual -> Encode.object [ ( "buffer", buffer actual ) ])


readResult : Result String ( Int, Bits.Buffer ) -> Encode.Value
readResult =
    result
        (\( value, actual ) ->
            Encode.object [ ( "value", Encode.int value ), ( "buffer", buffer actual ) ]
        )


writeAndRead : Int -> Int -> Bits.Buffer -> Encode.Value
writeAndRead width value initial =
    let
        written =
            Bits.write width value initial
    in
    Encode.object
        [ ( "write", writeResult written )
        , ( "read", written |> Result.andThen (\actual -> Bits.read width { actual | offset = initial.offset }) |> readResult )
        ]


main : Program () () Never
main =
    Platform.worker
        { init = \_ ->
            let
                empty = Bits.empty
                end = { empty | offset = 63 }
                bad = { empty | octets = Array.set 3 256 empty.octets }
                short = { empty | octets = Array.empty }
                negative = { empty | offset = -1 }
                overwritten = { empty | octets = Array.set 0 255 empty.octets }
            in
            ( ()
            , results <|
                Encode.list identity
                    [ readResult (Bits.read -1 empty)
                    , writeResult (Bits.write -1 0 empty)
                    , readResult (Bits.read 2 end)
                    , writeResult (Bits.write 2 3 end)
                    , readResult (Bits.read 1 short)
                    , writeResult (Bits.write 1 0 short)
                    , readResult (Bits.read 1 bad)
                    , writeResult (Bits.write 1 0 bad)
                    , readResult (Bits.read 1 negative)
                    , writeResult (Bits.write 2 -1 empty)
                    , writeResult (Bits.write 2 4 empty)
                    , writeResult (Bits.write 1 0 overwritten)
                    , writeAndRead 2 3 { empty | offset = 7 }
                    , readResult (Bits.read 0 { empty | offset = 64 })
                    , readResult (Bits.read 54 empty)
                    , writeResult (Bits.write 0 0 { empty | offset = 65 })
                    , readResult (Bits.read 1 { empty | octets = Array.set 7 -1 empty.octets })
                    , writeAndRead 53 9007199254740991 empty
                    , writeAndRead 53 4503599627370496 empty
                    , writeAndRead 53 7357130391268301 empty
                    , writeResult (Bits.write 0 0 { overwritten | offset = 64 })
                    , writeResult (Bits.write 0 1 { overwritten | offset = 64 })
                    ]
            )
        , update = \msg model -> never msg
        , subscriptions = \_ -> Sub.none
        }
