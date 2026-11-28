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
                , ( "crossValues", Encode.list (checkVector model) flags.crossVectors )
                , ( "invalidHex", flags.invalidHex |> List.filter (\value -> PhraseV9.encode model value == Err PhraseV9.InvalidHex) |> Encode.list Encode.string )
                , ( "rejected"
                  , flags.invalid
                        |> List.filter (\fixture -> PhraseV9.decode model fixture.phrase == Err PhraseV9.InvalidPhrase)
                        |> Encode.list (\fixture -> Encode.string fixture.caseName)
                  )
                ]


checkVector : PhraseV9.Model -> { value_hex : String, phrase : String } -> Encode.Value
checkVector model fixture =
    Encode.object
        [ ( "value_hex", Encode.string (Result.withDefault "decode error" (PhraseV9.decode model fixture.phrase)) )
        , ( "phrase", Encode.string (Result.withDefault "encode error" (PhraseV9.encode model fixture.value_hex)) )
        ]
