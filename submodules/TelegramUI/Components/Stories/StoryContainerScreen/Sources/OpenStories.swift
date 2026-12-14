import Foundation
import UIKit
import Display
import AccountContext
import SwiftSignalKit
import TelegramCore
import AvatarNode
import AlertComponent

public extension StoryContainerScreen {
    static func ayuConfirmOpeningStory(context: AccountContext, peerId: EnginePeer.Id, parentController: ViewController, progressPause: StoryProgressPauseContext? = nil) -> Signal<Bool, NoError> {
        if peerId == context.account.peerId {
            return .single(true)
        }
        return context.engine.data.get(
            TelegramEngine.EngineData.Item.Configuration.Ayu(),
            TelegramEngine.EngineData.Item.Configuration.StoryConfigurationState()
        )
        |> deliverOnMainQueue
        |> mapToSignal { [weak parentController] settings, storyConfiguration -> Signal<Bool, NoError> in
            let now = Int32(Date().timeIntervalSince1970)
            let stealthExpires = storyConfiguration.stealthModeState.activeUntilTimestamp ?? 0
            if !settings.ghostWarnBeforeStory || settings.ghostSuppressesStoryViewReports || stealthExpires > now {
                return .single(true)
            }
            return Signal { [weak parentController] subscriber in
                guard let parentController, parentController.window != nil else {
                    subscriber.putNext(false)
                    subscriber.putCompletion()
                    return EmptyDisposable
                }

                let strings = context.sharedContext.currentPresentationData.with { $0 }.strings
                var confirmed = false
                let alert = AlertScreen(
                    context: context,
                    title: "Открыть историю?",
                    text: "Автор может увидеть, что вы посмотрели историю.",
                    actions: [
                        .init(title: strings.Common_Cancel, type: .generic, action: {}),
                        .init(title: strings.OpenLinkConfirmation_Open, type: .default, action: {
                            confirmed = true
                        })
                    ]
                )
                alert.dismissed = { [weak parentController] _ in
                    // Start the existing viewer only after the alert leaves the window.
                    Queue.mainQueue().justDispatch {
                        progressPause?.update(nil)
                        subscriber.putNext(confirmed && parentController?.window != nil)
                        subscriber.putCompletion()
                    }
                }
                parentController.present(alert, in: .window(.root))
                progressPause?.update(alert)
                return ActionDisposable { [weak alert] in
                    Queue.mainQueue().justDispatch {
                        alert?.dismiss()
                    }
                }
            }
        }
    }

    static func ayuSingleStoryContent(context: AccountContext, storyId: EngineStoryId, confirmFrom parentController: ViewController?, progressPause: StoryProgressPauseContext? = nil) -> Signal<SingleStoryContentContextImpl, NoError> {
        let confirmation = parentController.map { parentController in
            ayuConfirmOpeningStory(context: context, peerId: storyId.peerId, parentController: parentController, progressPause: progressPause)
        } ?? .single(true)
        return confirmation
        |> filter { $0 }
        |> mapToSignal { _ -> Signal<SingleStoryContentContextImpl, NoError> in
            let storyContent = SingleStoryContentContextImpl(context: context, storyId: storyId, readGlobally: true)
            return storyContent.state
            |> take(1)
            |> map { _ in storyContent }
        }
    }

    static func openArchivedStories(context: AccountContext, parentController: ViewController, avatarNode: AvatarNode, sharedProgressDisposable: MetaDisposable?) {
        let storyContent = StoryContentContextImpl(context: context, isHidden: true, focusedPeerId: nil, singlePeer: false)
        let signal = storyContent.state
        |> take(1)
        |> mapToSignal { [weak parentController] state -> Signal<Void, NoError> in
            guard let parentController else {
                return .complete()
            }
            guard let slice = state.slice else {
                return .single(Void())
            }
            return ayuConfirmOpeningStory(context: context, peerId: slice.effectivePeer.id, parentController: parentController)
            |> filter { $0 }
            |> mapToSignal { _ -> Signal<Void, NoError> in
                return waitUntilStoryMediaPreloaded(context: context, peerId: slice.effectivePeer.id, storyItem: slice.item.storyItem)
                |> timeout(4.0, queue: .mainQueue(), alternate: .complete())
                |> map { _ -> Void in
                }
                |> then(.single(Void()))
            }
        }
        |> deliverOnMainQueue
        |> map { [weak parentController, weak avatarNode] _ -> Void in
            guard let parentController else {
                return
            }
            var transitionIn: StoryContainerScreen.TransitionIn?
            if let avatarNode {
                transitionIn = StoryContainerScreen.TransitionIn(
                    sourceView: avatarNode.view,
                    sourceRect: avatarNode.view.bounds,
                    sourceCornerRadius: avatarNode.view.bounds.width * 0.5,
                    sourceIsAvatar: false
                )
                avatarNode.isHidden = true
            }
            
            let storyContainerScreen = StoryContainerScreen(
                context: context,
                content: storyContent,
                transitionIn: transitionIn,
                transitionOut: { peerId, _ in
                    if let avatarNode {
                        let destinationView = avatarNode.view
                        return StoryContainerScreen.TransitionOut(
                            destinationView: destinationView,
                            transitionView: StoryContainerScreen.TransitionView(
                                makeView: { [weak destinationView] in
                                    let parentView = UIView()
                                    if let copyView = destinationView?.snapshotContentTree(unhide: true) {
                                        parentView.addSubview(copyView)
                                    }
                                    return parentView
                                },
                                updateView: { copyView, state, transition in
                                    guard let view = copyView.subviews.first else {
                                        return
                                    }
                                    let size = state.sourceSize.interpolate(to: state.destinationSize, amount: state.progress)
                                    transition.setPosition(view: view, position: CGPoint(x: size.width * 0.5, y: size.height * 0.5))
                                    transition.setScale(view: view, scale: size.width / state.destinationSize.width)
                                },
                                insertCloneTransitionView: nil
                            ),
                            destinationRect: destinationView.bounds,
                            destinationCornerRadius: destinationView.bounds.width * 0.5,
                            destinationIsAvatar: false,
                            completed: { [weak avatarNode] in
                                guard let avatarNode else {
                                    return
                                }
                                avatarNode.isHidden = false
                            }
                        )
                    } else {
                        return nil
                    }
                }
            )
            parentController.push(storyContainerScreen)
        }
        |> ignoreValues
        
        let disposable = avatarNode.pushLoadingStatus(signal: signal)
        if let sharedProgressDisposable {
            sharedProgressDisposable.set(disposable)
        }
    }
    
    static func openPeerStories(context: AccountContext, peerId: EnginePeer.Id, parentController: ViewController, avatarNode: AvatarNode?, sharedProgressDisposable: MetaDisposable? = nil) {
        return openPeerStoriesCustom(
            context: context,
            peerId: peerId,
            isHidden: false,
            singlePeer: true,
            parentController: parentController,
            transitionIn: { [weak avatarNode] in
                if let avatarNode {
                    let transitionIn = StoryContainerScreen.TransitionIn(
                        sourceView: avatarNode.view,
                        sourceRect: avatarNode.view.bounds,
                        sourceCornerRadius: avatarNode.view.bounds.width * 0.5,
                        sourceIsAvatar: false
                    )
                    avatarNode.isHidden = true
                    return transitionIn
                } else {
                    return nil
                }
            },
            transitionOut: { [weak avatarNode] _ in
                if let avatarNode {
                    let destinationView = avatarNode.view
                    return StoryContainerScreen.TransitionOut(
                        destinationView: destinationView,
                        transitionView: StoryContainerScreen.TransitionView(
                            makeView: { [weak destinationView] in
                                let parentView = UIView()
                                if let copyView = destinationView?.snapshotContentTree(unhide: true) {
                                    parentView.addSubview(copyView)
                                }
                                return parentView
                            },
                            updateView: { copyView, state, transition in
                                guard let view = copyView.subviews.first else {
                                    return
                                }
                                let size = state.sourceSize.interpolate(to: state.destinationSize, amount: state.progress)
                                transition.setPosition(view: view, position: CGPoint(x: size.width * 0.5, y: size.height * 0.5))
                                transition.setScale(view: view, scale: size.width / state.destinationSize.width)
                            },
                            insertCloneTransitionView: nil
                        ),
                        destinationRect: destinationView.bounds,
                        destinationCornerRadius: destinationView.bounds.width * 0.5,
                        destinationIsAvatar: false,
                        completed: { [weak avatarNode] in
                            guard let avatarNode else {
                                return
                            }
                            avatarNode.isHidden = false
                        }
                    )
                } else {
                    return nil
                }
            },
            setFocusedItem: { _ in
            },
            setProgress: { [weak avatarNode] signal in
                guard let avatarNode else {
                    return
                }
                let disposable = avatarNode.pushLoadingStatus(signal: signal)
                if let sharedProgressDisposable {
                    sharedProgressDisposable.set(disposable)
                }
            }
        )
    }
    
    static func openPeerStoriesCustom(
        context: AccountContext,
        peerId: EnginePeer.Id,
        focusOnId: Int32? = nil,
        isHidden: Bool,
        initialOrder: [EnginePeer.Id] = [],
        singlePeer: Bool,
        parentController: ViewController,
        transitionIn: @escaping () -> StoryContainerScreen.TransitionIn?,
        transitionOut: @escaping (EnginePeer.Id) -> StoryContainerScreen.TransitionOut?,
        setFocusedItem: @escaping (Signal<EngineStoryId?, NoError>) -> Void,
        setProgress: @escaping (Signal<Never, NoError>) -> Void,
        completion: @escaping (StoryContainerScreen) -> Void = { _ in }
    ) {
        let signal = ayuConfirmOpeningStory(context: context, peerId: peerId, parentController: parentController)
        |> filter { $0 }
        |> mapToSignal { _ -> Signal<(StoryContentContextImpl, StoryContentContextState), NoError> in
            let storyContent = StoryContentContextImpl(context: context, isHidden: isHidden, focusedPeerId: peerId, focusedStoryId: focusOnId, singlePeer: singlePeer, fixedOrder: initialOrder)
            return storyContent.state
            |> take(1)
            |> mapToSignal { state -> Signal<StoryContentContextState, NoError> in
                if let slice = state.slice {
                    #if DEBUG && false
                    if "".isEmpty {
                        return .single(state)
                        |> delay(4.0, queue: .mainQueue())
                    }
                    #endif

                    return waitUntilStoryMediaPreloaded(context: context, peerId: slice.effectivePeer.id, storyItem: slice.item.storyItem)
                    |> timeout(4.0, queue: .mainQueue(), alternate: .complete())
                    |> map { _ -> StoryContentContextState in
                    }
                    |> then(.single(state))
                } else {
                    return .single(state)
                }
            }
            |> map { (storyContent, $0) }
        }
        |> deliverOnMainQueue
        |> map { [weak parentController] storyContent, state -> Void in
            guard let parentController, state.slice != nil else {
                return
            }

            let transitionIn: StoryContainerScreen.TransitionIn? = transitionIn()
            
            let storyContainerScreen = StoryContainerScreen(
                context: context,
                content: storyContent,
                transitionIn: transitionIn,
                transitionOut: { peerId, _ in
                    return transitionOut(peerId)
                }
            )
            setFocusedItem(storyContainerScreen.focusedItem)
            parentController.push(storyContainerScreen)
            completion(storyContainerScreen)
        }
        |> ignoreValues
        
        setProgress(signal)
    }
}
