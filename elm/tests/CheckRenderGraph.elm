port module CheckRenderGraph exposing (main)

import Array exposing (Array)
import Bytes.Encode as Bytes
import Json.Encode as Encode
import Platform
import Sayable.PhraseV9.Model as Model


port results : Encode.Value -> Cmd msg


type alias Flags =
    { model : List Int
    , tokens : List (Maybe String)
    , begin : List Int
    , middle : List (List Int)
    , end32 : List (List Int)
    }


type alias Expected =
    { tokens : Array (Maybe String)
    , middle : Array (Array Int)
    , endings : Array (Array Int)
    }


main : Program Flags () Never
main =
    Platform.worker
        { init = \flags -> ( (), results (check flags) )
        , update = \message _ -> never message
        , subscriptions = \_ -> Sub.none
        }


check : Flags -> Encode.Value
check flags =
    let
        expected =
            { tokens = Array.fromList flags.tokens
            , middle = Array.fromList (List.map Array.fromList flags.middle)
            , endings = Array.fromList (List.map Array.fromList flags.end32)
            }
    in
    case Model.load (Bytes.encode (Bytes.sequence (List.map Bytes.unsignedInt8 flags.model))) of
        Err reason ->
            Encode.string reason

        Ok model ->
            let
                roots =
                    List.indexedMap (\i token -> ( i, token, Model.beginning i model )) flags.begin

                failures =
                    List.filter (\( row, token, beginning ) -> not (verifyBeginning expected row token beginning)) roots
            in
            Encode.object
                [ ( "roots", Encode.int (List.length roots) )
                , ( "firstTransitions", Encode.int (List.length roots * 64) )
                , ( "secondTransitions", Encode.int (List.length roots * 64 * 32) )
                , ( "failures", Encode.int (List.length failures) )
                ]


lookup : Int -> Int -> Array (Array a) -> Maybe a
lookup row digit rows =
    Array.get row rows |> Maybe.andThen (Array.get digit)


verifyEndings : Expected -> Int -> (Int -> Maybe String) -> Bool
verifyEndings expected context ending =
    List.all
        (\digit -> ending digit == (lookup context digit expected.endings |> Maybe.andThen (\id -> Array.get id expected.tokens |> Maybe.andThen identity)))
        (List.range 0 31)


verifyBeginning : Expected -> Int -> Int -> Maybe Model.Beginning -> Bool
verifyBeginning expected context token maybeBeginning =
    case maybeBeginning of
        Nothing ->
            False

        Just beginning ->
            Just (Model.beginningText beginning) == (Array.get token expected.tokens |> Maybe.andThen identity)
                && verifyEndings expected context (\digit -> Model.beginningEnding digit beginning)
                && List.all
                    (\digit ->
                        case ( lookup context digit expected.middle, Model.firstMiddle digit beginning ) of
                            ( Just id, Just middle ) ->
                                verifyMiddle expected id middle

                            _ ->
                                False
                    )
                    (List.range 0 63)


verifyMiddle : Expected -> Int -> Model.Middle -> Bool
verifyMiddle expected token middle =
    let
        context =
            token - 256
    in
    Just (Model.middleText middle) == (Array.get token expected.tokens |> Maybe.andThen identity)
        && verifyEndings expected context (\digit -> Model.middleEnding digit middle)
        && List.all
            (\digit ->
                case ( lookup context digit expected.middle, Model.secondMiddle digit middle ) of
                    ( Just id, Just last ) ->
                        Just (Model.lastText last) == (Array.get id expected.tokens |> Maybe.andThen identity)
                            && verifyEndings expected (id - 256) (\endDigit -> Model.lastEnding endDigit last)

                    _ ->
                        False
            )
            (List.range 0 31)
