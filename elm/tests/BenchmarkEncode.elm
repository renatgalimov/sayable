port module BenchmarkEncode exposing (main)

import Bytes.Encode as Bytes
import Platform
import Sayable.PhraseV9 as PhraseV9


port ready : Bool -> Cmd msg


port encodeBatch : (List String -> msg) -> Sub msg


port encoded : Int -> Cmd msg


type Msg
    = EncodeBatch (List String)


main : Program (List Int) (Maybe PhraseV9.Model) Msg
main =
    Platform.worker
        { init = \bytes ->
            let
                model =
                    PhraseV9.loadModel (Bytes.encode (Bytes.sequence (List.map Bytes.unsignedInt8 bytes))) |> Result.toMaybe
            in
            ( model, ready (model /= Nothing) )
        , update =
            \(EncodeBatch values) model ->
                ( model
                , encoded
                    (case model of
                        Nothing ->
                            -1

                        Just loaded ->
                            List.foldl
                                (\value total ->
                                    case PhraseV9.encode loaded value of
                                        Ok phrase ->
                                            total + String.length phrase

                                        Err _ ->
                                            -1000000000
                                )
                                0
                                values
                    )
                )
        , subscriptions = \_ -> encodeBatch EncodeBatch
        }
