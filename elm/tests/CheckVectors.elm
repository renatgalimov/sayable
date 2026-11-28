port module CheckVectors exposing (main)

import Bytes.Encode as Bytes
import Json.Encode as Encode
import Platform
import Sayable.PhraseV9 as PhraseV9


port vectorResults : Encode.Value -> Cmd msg


type alias Flags =
    { model : List Int
    , vectors : List { value_hex : String, phrase : String }
    , invalid : List { caseName : String, phrase : String }
    , invalidHex : List String
    , crossVectors : List { value_hex : String, phrase : String }
    }


main : Program Flags () Never
main =
    Platform.worker
        { init = \flags -> ( (), vectorResults (checkVectors flags) )
        , update = \message _ -> never message
        , subscriptions = \_ -> Sub.none
        }


checkVectors : Flags -> Encode.Value
checkVectors flags =
    case PhraseV9.loadModel (Bytes.encode (Bytes.sequence (List.map Bytes.unsignedInt8 flags.model))) of
        Err _ ->
            Encode.string "phrase-v9 model rejected"

        Ok model ->
            Encode.object
                [ ( "vectors", Encode.list (checkVector model) flags.vectors )
                , ( "reasons", Encode.list (decodeReason model) [ String.repeat 28 "a", String.join " " (List.repeat 10 "a"), "??? maan maan", "maan ??? maan", "maan maan", "maan maan maan", "maan maan maan matazion", "maan matakwara matarege", "maan matarege maitepai", "maan matarege matakwara" ] )
                , ( "crossValues", Encode.list (checkVector model) flags.crossVectors )
                , ( "invalidHex", flags.invalidHex |> List.filter (\value -> Result.toMaybe (PhraseV9.encode model value) == Nothing) |> Encode.list Encode.string )
                , ( "encodeReasons", Encode.list Encode.bool
                        [ PhraseV9.encode model "" == Err (PhraseV9.InvalidHex "invalid length: 0")
                        , PhraseV9.encode model "00000000000000000" == Err (PhraseV9.InvalidHex "invalid length: 17")
                        , PhraseV9.encode model "FFFFFFFFFFFFFFFF" == Err (PhraseV9.InvalidHex "invalid character at position 0: F")
                        , PhraseV9.encode model "000000000000000g" == Err (PhraseV9.InvalidHex "invalid character at position 15: g")
                        , PhraseV9.encode model "é000000000000000" == Err (PhraseV9.InvalidHex "invalid character at position 0: é")
                        ]
                  )
                , ( "rejected"
                  , flags.invalid
                        |> List.filter (\fixture -> Result.toMaybe (PhraseV9.decode model fixture.phrase) == Nothing)
                        |> Encode.list (\fixture -> Encode.string fixture.caseName)
                  )
                ]


decodeReason : PhraseV9.Model -> String -> Encode.Value
decodeReason model phrase =
    case PhraseV9.decode model phrase of
        Err (PhraseV9.InvalidPhrase reason) ->
            Encode.string reason

        Ok _ ->
            Encode.string "unexpected success"


checkVector : PhraseV9.Model -> { value_hex : String, phrase : String } -> Encode.Value
checkVector model fixture =
    Encode.object
        [ ( "value_hex", Encode.string (Result.withDefault "decode error" (PhraseV9.decode model fixture.phrase)) )
        , ( "phrase", Encode.string (Result.withDefault "encode error" (PhraseV9.encode model fixture.value_hex)) )
        ]
