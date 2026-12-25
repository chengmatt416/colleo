//! What Background sees when it works on Colleo's own screen (`own`): the
//! user's screen as long as nothing is open there, or when the model asks to
//! look, else its own. The two never mix: in global points its own screen lies
//! far to the right of every screen of the user, so a click that was planned
//! on a picture of the user's can not land on the other one.

use std::cell::Cell;
use std::rc::Rc;

use colleo_client_core::backend::{Capture, Frame, Input};
use colleo_client_core::plan::PlannedEvent;
use colleo_client_core::privacy::{CapturePlan, TargetBinding, WindowInfo};
use colleo_client_core::protocol::{DisplayInfo, Mode};

/// Where Colleo's own screen begins.
pub const OWN: f64 = 100_000.0;

/// The name to `open` for a look at the user's screen.
pub const USERS: &str = "user screen";

pub const ONLY_LOOKS: &str = "users_screen: that is the user's screen, and Background only looks at it";
pub const A_SNAP: &str = "users_screen_only: that app is a snap package, which runs only on the user's screen";
pub const NO_WINDOW: &str = "no_window_yet: it was started, but has shown no window so far";
pub const NOTHING_OPEN: &str = "users_screen: no app is open on Colleo's own screen yet";

/// Shared by the picture, the input and `open`.
#[derive(Clone)]
pub struct Side {
    /// Whether an app is open on Colleo's own screen.
    pub busy: Rc<dyn Fn() -> bool>,
    /// The model asked for a look at the user's screen.
    pub look: Rc<Cell<bool>>,
    /// Which one the last picture shows.
    pub own: Rc<Cell<bool>>,
}

impl Side {
    pub fn new(busy: impl Fn() -> bool + 'static) -> Side {
        Side {
            busy: Rc::new(busy),
            look: Rc::default(),
            own: Rc::new(Cell::new(true)),
        }
    }
}

pub struct Both {
    pub own: Box<dyn Capture>,
    /// None: the user shares no screen.
    pub theirs: Option<Box<dyn Capture>>,
    pub side: Side,
}

impl Both {
    fn on(&self) -> &dyn Capture {
        match &self.theirs {
            Some(theirs) if !self.side.own.get() => theirs.as_ref(),
            _ => self.own.as_ref(),
        }
    }

    fn on_mut(&mut self) -> &mut dyn Capture {
        match &mut self.theirs {
            Some(theirs) if !self.side.own.get() => theirs.as_mut(),
            _ => self.own.as_mut(),
        }
    }

    fn by(&self) -> f64 {
        if self.users() { 0.0 } else { OWN }
    }

    fn plan(&self, plan: &CapturePlan) -> CapturePlan {
        let back = |[x, y, w, h]: [f64; 4]| [x - self.by(), y, w, h];
        CapturePlan {
            region: back(plan.region),
            keep: plan.keep.as_ref().map(|k| k.iter().copied().map(back).collect()),
            ..plan.clone()
        }
    }
}

impl Capture for Both {
    fn refresh(&mut self) {
        let own = self.theirs.is_none() || ((self.side.busy)() && !self.side.look.get());
        self.side.own.set(own);
        self.on_mut().refresh();
    }

    fn displays(&self) -> Vec<DisplayInfo> {
        let mut all = self.on().displays();
        for d in &mut all {
            d.origin[0] += self.by();
        }
        all
    }

    fn display_bounds(&self, display: u32) -> Option<[f64; 4]> {
        let [x, y, w, h] = self.on().display_bounds(display)?;
        Some([x + self.by(), y, w, h])
    }

    fn windows(&self) -> Vec<WindowInfo> {
        let mut all = self.on().windows();
        for w in &mut all {
            w.rect[0] += self.by();
        }
        all
    }

    fn grab(&mut self, display: u32, plan: &CapturePlan) -> Result<Frame, String> {
        let plan = self.plan(plan);
        self.on_mut().grab(display, &plan)
    }

    fn look(&mut self, display: u32, plan: &CapturePlan, size: [u32; 2]) -> Result<Vec<u8>, String> {
        let plan = self.plan(plan);
        self.on_mut().look(display, &plan, size)
    }

    fn covered(&self) -> Vec<[f64; 4]> {
        self.on().covered()
    }

    fn users(&self) -> bool {
        self.theirs.is_some() && !self.side.own.get()
    }
}

/// Input for Colleo's own screen only.
pub struct OwnInput<I: Input> {
    pub input: I,
    pub side: Side,
}

impl<I: Input> Input for OwnInput<I> {
    fn name(&self) -> &'static str {
        "own-screen"
    }

    fn post(
        &mut self,
        events: &[PlannedEvent],
        mode: Mode,
        _target: Option<TargetBinding>,
    ) -> Result<&'static str, String> {
        if mode != Mode::Background {
            return Err("bad_command: Colleo's own screen is for Background".into());
        }
        let mut there = Vec::with_capacity(events.len());
        for e in events {
            there.push(match e {
                PlannedEvent::MouseMove { x, .. } if *x < OWN => return Err(ONLY_LOOKS.into()),
                PlannedEvent::MouseMove { x, y } => PlannedEvent::MouseMove { x: x - OWN, y: *y },
                e => e.clone(),
            });
        }
        let lets_go = |e: &PlannedEvent| matches!(e, PlannedEvent::KeyUp { .. } | PlannedEvent::MouseUp { .. });
        if !events.iter().all(lets_go) && !(self.side.busy)() {
            return Err(NOTHING_OPEN.into());
        }
        // Drive's own way: the pointer and the keyboard there are nobody else's.
        self.input.post(&there, Mode::Drive, None)
    }

    fn held(&self) -> Vec<String> {
        self.input.held()
    }

    fn release_all(&mut self) -> Result<Vec<String>, String> {
        self.input.release_all()
    }

    fn let_go(&mut self) -> Result<Vec<String>, String> {
        self.input.let_go()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::RefCell;

    struct Screen([f64; 4], Rc<RefCell<Vec<[f64; 4]>>>);

    impl Capture for Screen {
        fn displays(&self) -> Vec<DisplayInfo> {
            let [x, y, w, h] = self.0;
            vec![DisplayInfo {
                id: 1,
                width_pt: w,
                height_pt: h,
                scale: 1.0,
                origin: [x, y],
            }]
        }
        fn display_bounds(&self, _: u32) -> Option<[f64; 4]> {
            Some(self.0)
        }
        fn windows(&self) -> Vec<WindowInfo> {
            Vec::new()
        }
        fn grab(&mut self, _: u32, plan: &CapturePlan) -> Result<Frame, String> {
            self.1.borrow_mut().push(plan.region);
            Err("no picture in a test".into())
        }
    }

    #[test]
    fn it_looks_at_the_user_until_an_app_is_open_and_when_asked_to() {
        let (open, grabbed) = (Rc::new(Cell::new(false)), Rc::new(RefCell::new(Vec::new())));
        let busy = open.clone();
        let side = Side::new(move || busy.get());
        let mut both = Both {
            own: Box::new(Screen([0.0, 0.0, 1440.0, 900.0], grabbed.clone())),
            theirs: Some(Box::new(Screen([0.0, 0.0, 1920.0, 1080.0], grabbed.clone()))),
            side: side.clone(),
        };
        both.refresh();
        assert!(both.users());
        assert_eq!(both.display_bounds(1), Some([0.0, 0.0, 1920.0, 1080.0]));
        open.set(true);
        both.refresh();
        let own = both.display_bounds(1).unwrap();
        assert!(!both.users() && own == [OWN, 0.0, 1440.0, 900.0]);
        let plan = CapturePlan {
            region: own,
            keep: None,
            windows: None,
        };
        let _ = both.grab(1, &plan);
        assert_eq!(grabbed.borrow().as_slice(), [[0.0, 0.0, 1440.0, 900.0]]);
        side.look.set(true);
        both.refresh();
        assert!(both.users());
        both.theirs = None;
        both.refresh();
        assert!(!both.users(), "nothing is shared");
    }

    #[derive(Default)]
    struct Sent(Rc<RefCell<Vec<PlannedEvent>>>);

    impl Input for Sent {
        fn name(&self) -> &'static str {
            "test"
        }
        fn post(&mut self, e: &[PlannedEvent], mode: Mode, _: Option<TargetBinding>) -> Result<&'static str, String> {
            assert_eq!(mode, Mode::Drive);
            self.0.borrow_mut().extend(e.iter().cloned());
            Ok("test")
        }
    }

    #[test]
    fn nothing_planned_on_the_users_screen_is_ever_sent() {
        let (sent, open) = (Rc::default(), Rc::new(Cell::new(true)));
        let busy = open.clone();
        let mut input = OwnInput {
            input: Sent(Rc::clone(&sent)),
            side: Side::new(move || busy.get()),
        };
        let to = |x| [PlannedEvent::MouseMove { x, y: 5.0 }];
        assert_eq!(input.post(&to(700.0), Mode::Background, None), Err(ONLY_LOOKS.into()));
        assert!(input.post(&to(OWN + 7.0), Mode::Drive, None).is_err());
        assert!(sent.borrow().is_empty());
        input.post(&to(OWN + 7.0), Mode::Background, None).unwrap();
        assert_eq!(sent.borrow().as_slice(), to(7.0));
        open.set(false);
        let key = [PlannedEvent::KeyDown { key: "a".into() }];
        assert_eq!(input.post(&key, Mode::Background, None), Err(NOTHING_OPEN.into()));
        let up = [PlannedEvent::KeyUp { key: "a".into() }];
        assert!(
            input.post(&up, Mode::Background, None).is_ok(),
            "letting go always works"
        );
    }
}
