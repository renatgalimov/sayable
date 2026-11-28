port module CheckModel exposing (main)

import Bytes.Encode as Bytes
import Dict
import Json.Encode as Encode
import Platform
import Sayable.PhraseV9 as PhraseV9
import Sayable.PhraseV9.Model as Model

port results : Encode.Value -> Cmd msg

main : Program (List (List Int)) () Never
main =
    Platform.worker
        { init = \cases -> ( (), results (Encode.list check cases) )
        , update = \message _ -> never message
        , subscriptions = \_ -> Sub.none
        }

check : List Int -> Encode.Value
check values =
    case Model.load (Bytes.encode (Bytes.sequence (List.map Bytes.unsignedInt8 values))) of
        Err reason ->
            Encode.string (publicReason reason)

        Ok model ->
            let
                tables =
                    Model.decoding model
            in
            Encode.object
                [ ( "tokens", Encode.array (Maybe.map Encode.string >> Maybe.withDefault Encode.null) tables.tokens )
                , ( "begin", Encode.array Encode.int tables.beginnings )
                , ( "middle", Encode.array (Encode.array Encode.int) tables.middleRows )
                , ( "end32", Encode.array (Encode.array Encode.int) tables.endingRows )
                , ( "contexts", Encode.list Encode.int (Dict.toList tables.contextRows |> List.sortBy Tuple.second |> List.map Tuple.first) )
                ]


publicReason : PhraseV9.ModelError -> String
publicReason reason =
    reason
