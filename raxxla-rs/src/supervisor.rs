use anyhow::{Context, Result};
use std::process::Child;

#[cfg(windows)]
mod win {
    use anyhow::{Context, Result};
    use std::os::windows::io::AsRawHandle;
    use std::process::Child;
    use windows_sys::Win32::Foundation::{CloseHandle, HANDLE};
    use windows_sys::Win32::System::JobObjects::{
        AssignProcessToJobObject, CreateJobObjectW, JobObjectExtendedLimitInformation,
        SetInformationJobObject, JOBOBJECT_EXTENDED_LIMIT_INFORMATION,
        JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE,
    };

    pub struct Job {
        handle: HANDLE,
    }

    impl Job {
        pub fn new() -> Result<Self> {
            unsafe {
                let handle = CreateJobObjectW(std::ptr::null(), std::ptr::null());
                if handle.is_null() {
                    anyhow::bail!("CreateJobObjectW failed");
                }
                let mut info: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
                info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
                let ok = SetInformationJobObject(
                    handle,
                    JobObjectExtendedLimitInformation,
                    &mut info as *mut _ as *mut _,
                    std::mem::size_of::<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>() as u32,
                );
                if ok == 0 {
                    CloseHandle(handle);
                    anyhow::bail!("SetInformationJobObject failed");
                }
                Ok(Self { handle })
            }
        }

        pub fn assign(&self, child: &Child) -> Result<()> {
            unsafe {
                let proc = child.as_raw_handle() as HANDLE;
                let ok = AssignProcessToJobObject(self.handle, proc);
                if ok == 0 {
                    anyhow::bail!("AssignProcessToJobObject failed");
                }
            }
            Ok(())
        }
    }

    impl Drop for Job {
        fn drop(&mut self) {
            unsafe {
                if !self.handle.is_null() {
                    CloseHandle(self.handle);
                }
            }
        }
    }
}

pub struct Supervisor {
    #[cfg(windows)]
    job: win::Job,
}

impl Supervisor {
    pub fn new() -> Result<Self> {
        #[cfg(windows)]
        {
            let job = win::Job::new().context("failed to create job object")?;
            Ok(Self { job })
        }
        #[cfg(not(windows))]
        {
            Ok(Self {})
        }
    }

    pub fn track(&self, child: &Child) -> Result<()> {
        #[cfg(windows)]
        {
            self.job.assign(child).context("failed to assign process to job object")?;
        }
        #[cfg(not(windows))]
        {
            let _ = child;
        }
        Ok(())
    }
}
